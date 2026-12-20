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
        // RONDE40_SCREENSHOT_FENCE: create gated fenceLock.
        PersistenceStore.createDirIfNotFenced(dir)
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
        // RONDE40_SCREENSHOT_FENCE: tulis gagal/fenced = nil terang,
        // bukan sukses palsu menunjuk file yang tidak ada.
        guard PersistenceStore.writeProtectedAtomic(finalJPEG, to: fileURL) else { return nil }

        let aliasName = safePrefix.hasPrefix("pc") ? "pc_screenshot.jpg" : "browser_snapshot.jpg"
        let aliasURL = PersistenceStore.agentWorkspace.appendingPathComponent(aliasName)
        guard PersistenceStore.writeProtectedAtomic(finalJPEG, to: aliasURL) else { return nil }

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
                // RONDE40_SCREENSHOT_FENCE: hapus gated; false
                // (fenced/gagal) = berhenti, bukan lanjut menghapus.
                if !PersistenceStore.removeItemIfNotFenced(old) { break }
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

    /// Ronde 30 (B5): restore vault atomik-sebisa-mungkin. Snapshot
    /// nilai lama tiap account yang akan ditimpa; satu save gagal
    /// (atau Keychain terkunci) -> account yang sudah tertimpa
    /// di-rollback ke nilai lama (dihapus bila sebelumnya tidak ada)
    /// dan daftar gagal dikembalikan sebagai failedAccounts.
    /// restored = jumlah yang benar-benar tertanam sesudah rollback.
    @discardableResult
    static func restoreSecretsFromVaultReporting(_ map: [String: String])
        -> (restored: Int, failedAccounts: [String]) {
        // Ronde 19: allowlist account ekspor sah saja (lihat KeychainStore).
        let entries = map
            .filter { KeychainStore.isRestoreAllowedAccount($0.key) && !$0.value.isEmpty }
            .sorted { $0.key < $1.key }
        var oldValues: [String: String?] = [:]
        var failedAccounts: [String] = []
        for (account, _) in entries {
            switch KeychainStore.loadStatus(account: account) {
            case .ok(let v): oldValues[account] = v
            case .notFound: oldValues[account] = .some(nil)
            case .temporarilyUnavailable:
                // Terkunci: jangan timpa membabi buta tanpa snapshot.
                failedAccounts.append(account)
            }
        }
        var overwritten: [String] = []
        if failedAccounts.isEmpty {
            for (account, secret) in entries {
                if KeychainStore.save(secret, account: account) {
                    overwritten.append(account)
                } else {
                    failedAccounts.append(account)
                    break
                }
            }
        }
        guard failedAccounts.isEmpty else {
            // Rollback account yang sudah tertimpa ke nilai lama.
            for account in overwritten {
                let rolledBack: Bool
                if let old = oldValues[account] ?? nil {
                    rolledBack = KeychainStore.save(old, account: account)
                } else {
                    // RONDE39_KEYCHAIN_BOOL: rollback delete dilaporkan
                    // apa adanya, tidak diasumsikan tuntas.
                    rolledBack = KeychainStore.delete(account: account)
                }
                if !rolledBack { failedAccounts.append(account) }
            }
            NSLog("KeychainVaultHelper: restore vault gagal, %d account gagal, %d di-rollback",
                  failedAccounts.count, overwritten.count)
            return (restored: 0, failedAccounts: failedAccounts)
        }
        return (restored: overwritten.count, failedAccounts: [])
    }

    /// Wrapper signature lama (pemanggil lama tidak berubah).
    @discardableResult
    static func restoreSecretsFromVault(_ map: [String: String]) -> Int {
        restoreSecretsFromVaultReporting(map).restored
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
        // RONDE33_C3_SWIFT_BACKSLASH_VAR_NORMALIZE: selaraskan union
        // policy daemon (bays_daemon.py/bayybays_pcd.py). Backslash
        // escape dibuka paling awal, sebelum kutip: r\m, \rm,
        // rm\ -rf, \"...\" terbaca apa adanya. Lalu $IFS/${IFS...}
        // menjadi spasi pemisah, ${HOME...} menjadi <HOME>, dan
        // variabel lain ${VAR...}/$VAR menjadi <VAR> (kecuali
        // $HOME persis) agar command/target rm lewat variabel
        // terdeteksi di pcExecForbiddenTarget.
        cmd = cmd.replacingOccurrences(
            of: #"\\(.)"#, with: "$1", options: .regularExpression)
        cmd = cmd.replacingOccurrences(
            of: #"\$\{IFS[^}]*\}|\$IFS\b"#, with: " ",
            options: .regularExpression)
        cmd = cmd.replacingOccurrences(
            of: #"\$\{HOME[^}]*\}"#, with: "<HOME>",
            options: .regularExpression)
        cmd = cmd.replacingOccurrences(
            of: #"\$\{[A-Za-z_][A-Za-z0-9_]*[^}]*\}"#, with: "<VAR>",
            options: .regularExpression)
        cmd = cmd.replacingOccurrences(
            of: #"\$(?!HOME\b)[A-Za-z_][A-Za-z0-9_]*"#, with: "<VAR>",
            options: .regularExpression)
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
            // RONDE34_C2_CANON_DOT_COMPONENT: komponen sebelum
            // /.. yang persis "." atau ".." TIDAK boleh ikut
            // teresolusi: pola lama mengubah a/../.. menjadi a
            // dan x/../../etc menjadi x/etc (bypass gate rm).
            cmd = cmd.replacingOccurrences(
                of: #"/(?!\.\.?(?:/|\s|$|[;&|)`]))[^/\s;|&()<>`]+/\.\.(?=/|\s|$|[;&|)`])"#,
                with: "", options: .regularExpression)
            // RONDE33_C3_SWIFT_RM_DOT_STAR: "/." di akhir perintah
            // hanya dipangkas bila menempel pada path (mis.
            // /tmp/. -> /tmp); token "/." yang berdiri sendiri
            // (rm -rf /.) dipertahankan agar tertangkap daftar
            // target berbahaya, bukan hilang terpangkas.
            if cmd.hasSuffix("/."),
               let before = cmd.dropLast(2).last,
               !" \t\n;&|(`".contains(before) {
                cmd = String(cmd.dropLast(2))
            }
            if cmd == before { break }
        }
        return cmd
    }

    /// Target sensitif pada perintah terkanonik: direktori kredensial
    /// di <HOME> dan rm rekursif / atau <HOME> (termasuk di dalam
    /// $(...)/backtick) = hard-block PC_EXEC_FORBIDDEN_TARGET,
    /// bukan sekadar warning.
    static func pcExecForbiddenTarget(inCanonical cmd: String) -> Bool {
        // Ronde 30 (B2): .env*/.netrc/.npmrc/.pypirc/.envrc,
        // credentials*, .config/gcloud, .config/gh (relatif maupun
        // <HOME>). .env.example/.sample/.template dikecualikan.
        // RONDE33_C2_SWIFT_SECRET_PREFIX_EXEC: prefix secret
        // diperluas persis union daemon: .config/{bayybays-pcd,
        // google-chrome,chromium,BraveSoftware,microsoft-edge},
        // .local/share/{bays-daemon,bayybays-pcd,keyrings},
        // .mozilla, .password-store (relatif .config/.local/share
        // ikut ditutup seperti pola gcloud/gh lama). Nama secret:
        // id_rsa*/id_ed25519*/id_ecdsa* telanjang, *.pem/*.key/
        // *.p12/*.pfx, .git-credentials. Keunggulan Swift lama
        // (credentials*/.netrc/.pypirc/.env) dipertahankan.
        let sensitive = #"<HOME>/\.(?:ssh|aws|gnupg|kube|docker|azure|mozilla|password-store)(?:/|\s|$|[;&|)`])|<HOME>/\.config/(?:bays-daemon|bayybays-pcd|gcloud|gh|google-chrome|chromium|bravesoftware|microsoft-edge)(?:/|\s|$|[;&|)`])|<HOME>/\.local/share/(?:bays-daemon|bayybays-pcd|keyrings)(?:/|\s|$|[;&|)`])|/etc/(?:shadow|sudoers|gshadow)(?:\s|$|[;&|)`])|\.config/(?:gcloud|gh|bayybays-pcd|google-chrome|chromium|bravesoftware|microsoft-edge)(?:/|\s|$|[;&|)`])|\.local/share/(?:bays-daemon|bayybays-pcd|keyrings)(?:/|\s|$|[;&|)`])|(?:^|[\s=:(/])\.(?:mozilla|password-store)(?:/|\s|$|[;&|)`])|(?:^|[\s=:(/])\.(?:netrc|npmrc|pypirc|envrc)(?:\s|$|[;&|)`])|(?:^|[\s=:(/])credentials[a-z0-9._-]*(?:\s|$|[;&|)`])|\.env(?!\.(?:example|sample|template)\b)(?:\.[a-z0-9_-]+)?(?:\s|$|[;&|)`])|(?:^|[\s/])(?:\.git-credentials|id_(?:rsa|ed25519|ecdsa)[a-z0-9._-]*|[^/\s]*\.(?:pem|key|p12|pfx))(?:\s|$|[;&|)`])"#
        if cmd.range(of: sensitive, options: [.regularExpression, .caseInsensitive]) != nil {
            return true
        }
        let lower = cmd.lowercased()
        // RONDE33_C3_SWIFT_FIND_DELETE: find -delete dan
        // find -exec/-execdir rm|shred hard-block (union daemon).
        if lower.range(of: #"(?:^|[\s;&|(`])(?:\S*/)?find\b[^;&|]*\s-delete\b"#,
                       options: .regularExpression) != nil {
            return true
        }
        if lower.range(of: #"(?:^|[\s;&|(`])(?:\S*/)?find\b[^;&|]*-exec(?:dir)?\s+(?:\S*/)?(?:rm|shred)\b"#,
                       options: .regularExpression) != nil {
            return true
        }
        // <VAR> di posisi command (awal segmen, sesudah assignment
        // atau wrapper sudo/command/exec/xargs/dll) hard-block;
        // <VAR> sebagai argumen biasa (echo <VAR>) tetap sah.
        if cmd.range(of: #"(?:^|[;&|(`\n]\s*)(?:[A-Za-z_][A-Za-z0-9_]*=[^\s;&|]*\s+)*(?:(?:sudo|command|builtin|exec|nohup|time|xargs)\s+(?:-\S+\s+)*)?<VAR>(?:\s|$|[;&|)])"#,
                     options: .regularExpression) != nil {
            return true
        }
        // RONDE33_C3_SWIFT_RM_DOT_STAR: pindai rm per segmen
        // ;&| (dan baris baru) agar target segmen lain tidak
        // memicu false-positive lintas segmen (rm -rf /tmp/x;
        // echo / lolos). Logika -- (seenDashDash): flag sesudah
        // -- adalah target, bukan opsi (rm -- -rf / lolos).
        // Target rekursif berbahaya: /, /*, /., <HOME> dan
        // variannya, ., ./, *. Token rm <VAR>/<VAR>/... selalu
        // ditolak (target lewat variabel tak terverifikasi).
        let dangerousTargets: Set<String> = [
            "/", "/*", "/.", "<HOME>", "<HOME>/", "<HOME>/.",
            "<HOME>/*", ".", "./", "*",
            // RONDE34_C1_RM_PARENT_GLOB: induk & glob cwd/induk
            // (rm -rf .., ../, ../*, ./*, ../..) sama berbahayanya
            // dengan . dan *; subfolder bernama (./build,
            // ../build, build) tetap sah.
            "..", "../", "../*", "./*", "../..", "../../",
            "../../*", "./.", "../.", "./..", "./../", "./../*",
        ]
        // RONDE34_C1_RM_PARENT_GLOB: rantai ../ murni berapa pun
        // dalamnya (../../../, ../../..) dan glob di ujungnya
        // (../../*) juga berbahaya; ../nama tetap sah.
        // RONDE34_C3_RM_NET_DEPTH: hitung kedalaman bersih token
        // relatif: build/.. dan a/b/../.. = cwd, a/../.. =
        // induk, */.. = cwd; build/../other dan ../build sah.
        func isParentChainTarget(_ tok: String) -> Bool {
            // RONDE34_C4_RM_TILDE_USER: sisa ~user/~+/~- pasca
            // kanonik (~/ dan ~ telanjang sudah jadi <HOME>).
            if tok.hasPrefix("~") { return true }
            let systemRoots: Set<String> = [
                "etc", "usr", "var", "bin", "sbin", "system",
                "library", "applications", "private", "opt",
                "boot", "dev", "proc", "sys",
            ]
            if tok.hasPrefix("/") || tok.hasPrefix("<HOME>") {
                // RONDE34_C5_RM_ABSOLUTE_STACK: resolusi stack
                // dengan akar tak bisa di-pop: <HOME>/.., /..,
                // /../etc, <HOME>/../etc berbahaya; hasil akhir
                // direktori sistem tingkat atas (/etc, /usr)
                // berbahaya; /tmp/x, <HOME>/project/build sah.
                var stack: [String] = []
                var escapes = 0
                for part in tok.lowercased()
                    .split(separator: "/").map(String.init) {
                    if part == "." || part == "<home>" {
                        continue
                    } else if part == ".." {
                        if stack.isEmpty { escapes += 1 }
                        else { stack.removeLast() }
                    } else {
                        stack.append(part)
                    }
                }
                if escapes > 0 { return true }
                if tok.hasPrefix("<HOME>") {
                    return stack.isEmpty || stack == ["*"]
                        || stack == [".*"] || stack == ["**"]
                }
                if stack.isEmpty { return true }
                if let first = stack.first,
                   systemRoots.contains(first),
                   stack.count == 1
                    || (stack.count == 2
                        && (stack[1] == "*" || stack[1] == ".")) {
                    return true
                }
                return false
            }
            var stack: [String] = []
            var escapes = 0
            for part in tok.split(separator: "/").map(String.init) {
                if part == "." {
                    continue
                } else if part == ".." {
                    if stack.isEmpty { escapes += 1 }
                    else { stack.removeLast() }
                } else {
                    stack.append(part)
                }
            }
            if stack.isEmpty { return true }
            // RONDE34_C4_RM_ESCAPES2_GLOB: naik >=2 tingkat
            // (../../etc) ditolak — gate stateless tidak tahu
            // kedalaman cwd; ../build (1 tingkat) tetap sah.
            // Glob cwd utuh .*/**/* juga berbahaya.
            if escapes >= 2 { return true }
            if stack.count == 1,
               ["*", "**", ".*"].contains(stack[0]) {
                return true
            }
            return escapes > 0 && stack == ["*"]
        }
        for segment in cmd.components(
            separatedBy: CharacterSet(charactersIn: ";&|\n")) {
            let tokens = segment
                .components(separatedBy: CharacterSet(charactersIn: " \t"))
                .map { $0.trimmingCharacters(
                    in: CharacterSet(charactersIn: "()`$")) }
                .filter { !$0.isEmpty }
            for idx in tokens.indices {
                let base = (tokens[idx] as NSString)
                    .lastPathComponent.lowercased()
                guard base == "rm" else { continue }
                // RONDE34_C6_RM_TWO_PASS: GNU rm mem-permutasi
                // opsi sesudah operand (rm .. -rf), jadi pass-1
                // tentukan rekursif dari semua token sebelum --,
                // pass-2 cek semua target. Flag panjang selain
                // --recursive (--force/--verbose) bukan rekursif.
                let args = Array(tokens.dropFirst(idx + 1))
                var recursive = false
                for tok in args {
                    if tok == "--" { break }
                    if tok == "--recursive" {
                        recursive = true
                    } else if tok.hasPrefix("-"), !tok.hasPrefix("--"),
                              tok.count > 1,
                              tok.dropFirst().contains(
                                where: { $0 == "r" || $0 == "R" }) {
                        recursive = true
                    }
                }
                var seenDashDash = false
                for tok in args {
                    if tok == "--", !seenDashDash {
                        seenDashDash = true
                    } else if !seenDashDash, tok.hasPrefix("-"),
                              tok.count > 1 {
                        continue
                    } else if tok == "<VAR>" || tok.hasPrefix("<VAR>/") {
                        return true
                    } else if recursive,
                              dangerousTargets.contains(tok)
                                || isParentChainTarget(tok) {
                        return true
                    }
                }
            }
        }
        return false
    }

    /// RONDE33_C2_SWIFT_CWD_PROTECTED: cwd agent yang sensitif
    /// atau induk terproteksi ditolak gate (daemon menilai ulang
    /// dengan path ter-resolve). cwd <HOME> sendiri tetap sah
    /// (default daemon, memblokirnya hanya friksi tanpa gain),
    /// tetapi /, /etc, <HOME>/.config, <HOME>/.local,
    /// <HOME>/.local/share dan semua prefix/komponen secret
    /// (termasuk bentuk relatif .ssh, .config/google-chrome)
    /// ditolak agar path relatif tidak mengitari pola <HOME>.
    static func pcCwdProtected(inCanonical rawCwd: String) -> Bool {
        var cwd = rawCwd.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        while cwd.count > 1, cwd.hasSuffix("/") {
            cwd = String(cwd.dropLast())
        }
        if cwd.isEmpty || cwd == "<home>" || cwd == "." { return false }
        let ancestors: Set<String> = [
            "/", "/etc", "<home>/.config", "<home>/.local",
            "<home>/.local/share", ".config", ".local",
            ".local/share",
        ]
        if ancestors.contains(cwd) { return true }
        let protectedComponents: Set<String> = [
            ".ssh", ".aws", ".gnupg", ".kube", ".docker", ".azure",
            ".mozilla", ".password-store", "google-chrome",
            "chromium", "bravesoftware", "microsoft-edge",
            "keyrings", "bays-daemon", "bayybays-pcd", "gcloud",
            "gh", "systemd",
        ]
        // "gh"/"systemd" hanya sensitif di bawah .config; komponen
        // telanjang bernama sama di tempat lain tidak diblokir.
        let components = cwd.split(separator: "/").map(String.init)
        for (i, comp) in components.enumerated() {
            if comp == "gh" || comp == "systemd" {
                if i > 0, components[i - 1] == ".config" { return true }
            } else if protectedComponents.contains(comp) {
                return true
            }
        }
        return cwd == "/etc/shadow" || cwd == "/etc/gshadow"
            || cwd == "/etc/sudoers"
    }

    /// Ronde 30 (B2): dump environment hanya di posisi perintah
    /// (env/printenv/set/export tanpa perintah lanjutan, atau
    /// /proc/*/environ). "environment" sebagai argumen biasa aman;
    /// `env VAR=x perintah` dan `set -o pipefail` tetap sah.
    static func pcExecEnvDump(inCanonical cmd: String) -> Bool {
        if cmd.range(of: #"/proc/(?:self|\d+|\*)/environ\b"#,
                     options: .regularExpression) != nil {
            return true
        }
        var normalized = cmd
        for sep in ["$(", "`", "(", ")", "\n"] {
            normalized = normalized.replacingOccurrences(of: sep, with: ";")
        }
        for segment in normalized.split(whereSeparator: { ";|&".contains($0) }) {
            var tokens = segment
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map(String.init)
            // Lewati assignment + wrapper (sudo/command/exec/xargs/dll)
            // dan flag-nya agar perintah sebenarnya yang dinilai.
            while let first = tokens.first {
                let base = (first as NSString).lastPathComponent.lowercased()
                let isAssignment = first.range(
                    of: #"^[A-Za-z_][A-Za-z0-9_]*="#,
                    options: .regularExpression) != nil
                if isAssignment || first.hasPrefix("-")
                    || ["sudo", "command", "builtin", "exec", "nohup",
                        "time", "xargs"].contains(base) {
                    tokens.removeFirst()
                } else { break }
            }
            guard let head = tokens.first else { continue }
            let base = (head as NSString).lastPathComponent.lowercased()
            let rest = Array(tokens.dropFirst())
            switch base {
            case "printenv":
                return true
            case "env":
                let commandToken = rest.first {
                    !$0.hasPrefix("-") && !$0.contains("=")
                }
                guard let commandToken else { return true }
                let inner = (commandToken as NSString)
                    .lastPathComponent.lowercased()
                if inner == "printenv" || inner == "env" { return true }
            case "set", "export":
                if rest.isEmpty || rest.contains("-p") { return true }
            default:
                break
            }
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
            // Ronde 30 (B2): dump environment ditolak berkode tetap.
            if pcExecEnvDump(inCanonical: canonical) {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "ENV_DUMP_FORBIDDEN: perintah dump environment (env/printenv/set/export atau /proc/*/environ) diblokir keras oleh Policy Gate.",
                    riskWarnings: [])
            }
            if pcExecForbiddenTarget(inCanonical: canonical) {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "PC_EXEC_FORBIDDEN_TARGET: perintah menyentuh target sensitif (kredensial <HOME> atau rm rekursif / / <HOME>) dan diblokir keras oleh Policy Gate.",
                    riskWarnings: [])
            }
            // RONDE33_C2_SWIFT_CWD_PROTECTED: cwd ikut dinilai
            // gate (pemanggil menyertakannya di JSON argumen).
            if let cwdRaw = args["cwd"] as? String,
               !cwdRaw.trimmingCharacters(
                   in: .whitespacesAndNewlines).isEmpty,
               pcCwdProtected(
                   inCanonical: canonicalizePCExecCommand(cwdRaw)) {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "PC_CWD_PROTECTED: direktori kerja '\(cwdRaw)' sensitif/induk terproteksi dan diblokir keras oleh Policy Gate.",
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
            var normalizedPath = lowerPath
            while normalizedPath.count > 1, normalizedPath.hasSuffix("/") {
                normalizedPath = String(normalizedPath.dropLast())
            }
            // Ronde 30 (B2): target kredensial yang sama seperti exec.
            // RONDE33_C2_SWIFT_PC_FILE_SECRET_PREFIX: forbiddenFile
            // diperluas union daemon: komponen profil browser/
            // keyring/daemon, suffix kunci .pem/.key/.p12/.pfx/
            // .keystore, prefix id_rsa/id_ed25519/id_ecdsa/id_dsa,
            // .git-credentials/.dockercfg/.bashrc/.profile/.zshrc,
            // prefix .docker/.azure/.config/systemd. Keunggulan
            // Swift lama (.env* kecuali example/sample/template,
            // credentials*, .netrc/.npmrc/.pypirc/.envrc) tetap.
            let components = lowerPath.split(separator: "/").map(String.init)
            let protectedComponents: Set<String> = [
                "google-chrome", "chromium", "bravesoftware",
                "microsoft-edge", ".mozilla", "keyrings",
                ".password-store", "bays-daemon", "bayybays-pcd",
            ]
            let secretSuffixes = [".pem", ".key", ".p12", ".pfx", ".keystore"]
            let secretPrefixes = ["id_rsa", "id_ed25519", "id_ecdsa", "id_dsa"]
            let secretNames: Set<String> = [
                ".netrc", ".npmrc", ".pypirc", ".envrc",
                ".git-credentials", ".dockercfg", ".bashrc",
                ".profile", ".zshrc",
            ]
            let forbiddenFile = components.contains { comp in
                    protectedComponents.contains(comp)
                    || secretNames.contains(comp)
                    || secretSuffixes.contains { comp.hasSuffix($0) }
                    || secretPrefixes.contains { comp.hasPrefix($0) }
                    || (comp.hasPrefix(".env")
                        && ![".env.example", ".env.sample", ".env.template"].contains(comp))
                    || comp.hasPrefix("credentials")
                }
                || lowerPath.contains("/.config/gcloud")
                || lowerPath.contains("/.config/gh")
                || lowerPath.hasPrefix(".config/gcloud")
                || lowerPath.hasPrefix(".config/gh")
                || normalizedPath == "<home>/.docker"
                || normalizedPath.hasPrefix("<home>/.docker/")
                || normalizedPath == ".docker"
                || normalizedPath.hasPrefix(".docker/")
                || normalizedPath == "<home>/.azure"
                || normalizedPath.hasPrefix("<home>/.azure/")
                || normalizedPath == ".azure"
                || normalizedPath.hasPrefix(".azure/")
                || normalizedPath == "<home>/.config/systemd"
                || normalizedPath.hasPrefix("<home>/.config/systemd/")
                || normalizedPath == ".config/systemd"
                || normalizedPath.hasPrefix(".config/systemd/")
            if forbiddenFile
                || lowerPath.contains("bays-daemon/config.json")
                || lowerPath.contains("<home>/.ssh")
                || lowerPath.contains("<home>/.aws")
                || lowerPath.contains("<home>/.gnupg")
                || lowerPath.contains("<home>/.kube")
                || lowerPath.contains(".ssh/id_")
                || lowerPath.contains(".ssh/authorized_keys")
                || normalizedPath == "/etc/shadow"
                || normalizedPath == "/etc/gshadow"
                || normalizedPath == "/etc/sudoers" {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "Path sensitif '\(path)' dilindungi oleh Policy Gate dan tidak boleh disentuh agent.",
                    riskWarnings: []
                )
            }
            // RONDE33_C2_SWIFT_PC_FILE_ANCESTOR_ETC: mutasi induk
            // terproteksi {home, ~/.config, ~/.local,
            // ~/.local/share, /} ditolak; write/delete (dan
            // mkdir/upload) /etc/* ditolak; baca /etc/gshadow
            // sudah ditolak di atas untuk semua op. Baca/list
            // induk tetap sah.
            let mutatingOps: Set<String> = ["write", "delete", "mkdir", "upload"]
            if mutatingOps.contains(op) {
                let ancestors: Set<String> = [
                    "/", "<home>", "<home>/.config", "<home>/.local",
                    "<home>/.local/share", ".config", ".local",
                    ".local/share", ".",
                ]
                if ancestors.contains(normalizedPath) {
                    return PolicyAssessment(
                        allowed: false,
                        blockReason: "PROTECTED_ANCESTOR_MUTATION_BLOCKED: '\(path)' adalah induk path terproteksi, mutasi agent ditolak oleh Policy Gate.",
                        riskWarnings: [])
                }
                if normalizedPath == "/etc"
                    || normalizedPath.hasPrefix("/etc/") {
                    return PolicyAssessment(
                        allowed: false,
                        blockReason: "ETC_MUTATION_BLOCKED: agent tidak diizinkan memodifikasi /etc ('\(path)').",
                        riskWarnings: [])
                }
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
            // RONDE33_C4_SWIFT_VM_DELETE_AGENT_FORBIDDEN: delete VM
            // lewat gate agent selalu ditolak (daemon: origin agent
            // tidak boleh delete-VM); stop tetap warning.
            if act == "delete" {
                return PolicyAssessment(
                    allowed: false,
                    blockReason: "VM_DELETE_AGENT_FORBIDDEN: menghapus instance VM/Container '\(vmName)' hanya untuk origin user, ditolak untuk agent oleh Policy Gate.",
                    riskWarnings: [])
            }
            var warnings: [String] = []
            if act == "stop" {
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
