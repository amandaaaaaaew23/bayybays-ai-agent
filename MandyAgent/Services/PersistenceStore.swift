import Foundation
import UIKit
import CryptoKit
import ImageIO

/// Cache thumbnail gambar berbatas memori (45 MB) + downsampling ImageIO anti-OOM.
enum ImageThumbnailCache {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.totalCostLimit = 45 * 1024 * 1024
        c.countLimit = 140
        return c
    }()

    static func thumbnail(mediaFileName: String?, base64Fallback: String?, maxPixelSize: Int) -> UIImage? {
        let clampedPx = max(min(maxPixelSize, 2048), 64)
        let keyBase: String
        if let m = mediaFileName, !m.isEmpty {
            keyBase = "file:\(m):\(clampedPx)"
        } else if let b = base64Fallback, !b.isEmpty {
            keyBase = "b64:\(b.count):\(b.prefix(32)):\(b.suffix(24)):\(clampedPx)"
        } else {
            return nil
        }
        let cacheKey = keyBase as NSString
        if let hit = cache.object(forKey: cacheKey) {
            return hit
        }

        let imageSource: CGImageSource?
        let sourceOpts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        if let m = mediaFileName, !m.isEmpty {
            let safeName = (m as NSString).lastPathComponent
            let url = PersistenceStore.chatMediaDir.appendingPathComponent(safeName)
            guard FileManager.default.fileExists(atPath: url.path) else { return nil }
            imageSource = CGImageSourceCreateWithURL(url as CFURL, sourceOpts as CFDictionary)
        } else if let b = base64Fallback,
                  let rawData = CappedBase64.decode(b, maxDecodedBytes: CappedBase64.mediaMaxBytes) {
            imageSource = CGImageSourceCreateWithData(rawData as CFData, sourceOpts as CFDictionary)
        } else {
            return nil
        }

        guard let src = imageSource else { return nil }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedPx,
        ]
        guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary) else {
            return nil
        }
        let img = UIImage(cgImage: cgThumb)
        let cost = cgThumb.bytesPerRow * cgThumb.height
        cache.setObject(img, forKey: cacheKey, cost: max(cost, 1024))
        return img
    }
}

/// Penyimpanan lokal: settings.json + satu file per chat di Documents/bays/ (migrasi aman dari MandyAgent)
/// Folder ini terekspos ke aplikasi Files (UIFileSharingEnabled) supaya user
/// punya akses penuh ke datanya sendiri.
enum PersistenceStore {
    // ronde31-root-migration-serialized-recursive-once
    private static let rootLock = NSRecursiveLock()
    // RONDE36_RESTORE_FENCE: selama restore Drive (unduh->swap->
    // reload terverifikasi) semua tulisan lokal di-drop terang-
    // terangan, bukan menimpa/menciptakan ulang root di tengah swap
    // atau mengotori manifest. Drop, bukan blocking: restore butuh
    // MainActor untuk lanjut, blocking = deadlock. Edit user selama
    // restore memang ditimpa reload; fence membuatnya eksplisit.
    private static let fenceLock = NSLock()
    // RONDE49_FENCE_TOKEN: fence dimiliki token, bukan boolean.
    // Clear unconditional lama bisa membuka fence pemilik lain
    // (transfer implisit restore->recoveryHeld jalur preserve).
    // Token hanya bisa dibuat PersistenceStore (fileprivate init);
    // release token asing/stale = no-op karena tidak ada di set.
    struct RestoreFenceToken: Hashable, Sendable {
        fileprivate let id: UUID
        fileprivate init() { id = UUID() }
    }
    private static var _fenceOwners: Set<RestoreFenceToken> = []
    // RONDE40_RESTORE_GENERATION: epoch restore. Fence saja tidak
    // cukup: antrean pra-restore yang baru jalan SESUDAH fence
    // dibuka lagi (swap selesai) lolos cek fence dan menimpa data
    // hasil restore. Penulis async menangkap generation di pintu
    // masuknya; mutator membandingkan dengan nilai kini dan
    // men-drop tulisan generasi basi. Bump HANYA oleh klaster
    // restore saat swap commit/bundle (bukan di releaseRestoreFence:
    // restore gagal/rollback tanpa swap tidak boleh membatalkan
    // tulisan sah generasi berjalan).
    private static var _restoreGeneration = 0
    nonisolated static var currentRestoreGeneration: Int {
        fenceLock.lock(); defer { fenceLock.unlock() }
        return _restoreGeneration
    }
    nonisolated static func bumpRestoreGeneration() {
        fenceLock.lock(); _restoreGeneration += 1; fenceLock.unlock()
    }
    /// RONDE40_DIR_GATE: cek fence + createDirectory atomik di bawah
    /// fenceLock (acquireRestoreFence mengambil fenceLock yang sama
    /// untuk menyalakan fence, jadi create tidak bisa mendarat di
    /// tengah swap). false = fenced, direktori TIDAK dibuat.
    /// Pemanggil tetap menerima URL murni untuk dibaca/ditulis
    /// lewat jalur gated masing-masing.
    @discardableResult
    nonisolated static func createDirIfNotFenced(_ dir: URL) -> Bool {
        fenceLock.lock(); defer { fenceLock.unlock() }
        if !_fenceOwners.isEmpty { return false } // RONDE49_FENCE_TOKEN
        try? FileManager.default.createDirectory(
            at: dir, withIntermediateDirectories: true)
        return true
    }
    // RONDE38_FENCE_GATE: cek-lalu-tulis tanpa lock bersama menyisakan
    // jendela TOCTOU (writer lolos cek sebelum fence, mendarat di root
    // hasil swap). saveDataReporting/deleteChat memegang writeGate
    // selama cek+tulis; acquireRestoreFence mengambil gate yang sama
    // sehingga menunggu writer in-flight selesai dulu. Urutan lock
    // selalu writeGate -> fenceLock; gate tidak pernah mengambil
    // activityLock/rootLock, jadi tidak ada inversi.
    private static let writeGate = NSLock()
    // RONDE49_FENCE_TOKEN: acquire menunggu writer in-flight
    // (writeGate -> fenceLock, urutan sama begin lama); pemilik
    // wajib release tokennya sendiri, tidak bisa membuka fence
    // pemilik lain.
    nonisolated static func acquireRestoreFence() -> RestoreFenceToken {
        let token = RestoreFenceToken()
        writeGate.lock()
        fenceLock.lock(); _fenceOwners.insert(token); fenceLock.unlock()
        writeGate.unlock()
        return token
    }
    /// Hapus file hanya bila tidak fenced, atomik terhadap acquire fence.
    @discardableResult
    nonisolated static func removeItemIfNotFenced(_ url: URL) -> Bool {
        writeGate.lock(); defer { writeGate.unlock() }
        if isRestoreFenced { return false } // RONDE38_FENCE_GATE
        try? FileManager.default.removeItem(at: url)
        return !FileManager.default.fileExists(atPath: url.path)
    }
    /// RONDE39_WRITE_GATE: mutasi file di luar saveDataReporting
    /// (workspace/JS) wajib atomik terhadap acquireRestoreFence:
    /// cek fence + mutasi di bawah writeGate yang sama. false =
    /// fenced, body TIDAK dijalankan. Body tidak boleh memanggil
    /// saveDataReporting/removeItemIfNotFenced (gate non-rekursif).
    @discardableResult
    nonisolated static func withWriteGateIfNotFenced(_ body: () -> Void) -> Bool {
        writeGate.lock(); defer { writeGate.unlock() }
        if isRestoreFenced { return false }
        body()
        return true
    }
    // RONDE49_FENCE_TOKEN: release hanya token sendiri; nil/
    // stale/asing = no-op. fenceLock saja (asimetri lama vs
    // acquire dianalisis aman: begin berikutnya menunggu
    // writeGate, writer gated yang lolos memang boleh menulis).
    nonisolated static func releaseRestoreFence(
        _ token: RestoreFenceToken?) {
        guard let token else { return }
        fenceLock.lock(); _fenceOwners.remove(token); fenceLock.unlock()
    }
    static var isRestoreFenced: Bool {
        fenceLock.lock(); defer { fenceLock.unlock() }
        return !_fenceOwners.isEmpty // RONDE49_FENCE_TOKEN
    }
    /// RONDE51_INTENT_RECOVERY_GATE: artefak recovery launch yang
    /// belum diputuskan (staging/rollback/jurnal restore Drive +
    /// jurnal bundle) atau fence aktif. Murni fileExists dari URL
    /// tanpa menciptakan root — getter root/agentWorkspace justru
    /// menciptakan root kosong yang mengubah cabang recovery
    /// (staging satu-satunya salinan bisa terhapus, rollback kalah
    /// dari root kosong). Jalur headless (intent Shortcut) wajib
    /// fail-closed selama ini true; recovery hanya di launch UI.
    nonisolated static var launchRecoveryPending51: Bool {
        if isRestoreFenced || bundleJournalPending { return true }
        let docs = rootURLWithoutCreating.deletingLastPathComponent()
        let fm = FileManager.default
        return fm.fileExists(atPath: docs.appendingPathComponent(
                ".bays-restore-staging").path)
            || fm.fileExists(atPath: docs.appendingPathComponent(
                ".bays-restore-rollback").path)
            || fm.fileExists(atPath: docs.appendingPathComponent(
                ".bays-restore-journal.json").path)
    }
    /// RONDE51_HISTORY_STATE: keadaan load riwayat async bersama
    /// proses (0 belum mulai, 1 memuat, 2 termuat). Intent headless
    /// tidak punya instance AppStore; selama 1, appendActivityItem
    /// RMW di luar pengetahuan store bisa tertimpa flush sesudah
    /// merge. 0 tanpa artefak pending tetap boleh: RMW disk
    /// otoritatif, merge launch berikutnya membacanya.
    private static let historyStateLock51 = NSLock()
    private static var _historyLoadState51 = 0
    nonisolated static func markHistoryLoadStarted51() {
        historyStateLock51.lock(); _historyLoadState51 = 1
        historyStateLock51.unlock()
    }
    nonisolated static func markHistoryLoaded51() {
        historyStateLock51.lock(); _historyLoadState51 = 2
        historyStateLock51.unlock()
    }
    nonisolated static var historyLoadInProgress51: Bool {
        historyStateLock51.lock(); defer { historyStateLock51.unlock() }
        return _historyLoadState51 == 1
    }
    private static let activityLock = NSRecursiveLock()
    /// RONDE35_B2_ROOT_PURE: URL root tanpa menciptakan direktori/
    /// migrasi — recovery restore wajib bisa membedakan root hilang
    /// vs root kosong ciptaan getter.
    static var rootURLWithoutCreating: URL {
        FileManager.default.urls(for: .documentDirectory,
                                 in: .userDomainMask)[0]
            .appendingPathComponent("bays", isDirectory: true)
    }
    static var root: URL {
        // RONDE37_FENCE_PURE_ROOT: getter tidak boleh menciptakan
        // ulang root di tengah swap restore (moveItem staging gagal
        // karena tujuan ada) — kembalikan URL murni saat fence.
        if isRestoreFenced { return rootURLWithoutCreating }
        rootLock.lock(); defer { rootLock.unlock() }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("bays", isDirectory: true)
        let legacy = docs.appendingPathComponent("MandyAgent", isDirectory: true)
        let fm = FileManager.default
        // RONDE40_DIR_GATE: move migrasi legacy + create root gated
        // fenceLock (cek+mutasi atomik terhadap acquireRestoreFence).
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: legacy.path) {
            fenceLock.lock()
            if _fenceOwners.isEmpty { try? fm.moveItem(at: legacy, to: dir) } // RONDE49_FENCE_TOKEN
            fenceLock.unlock()
        }
        createDirIfNotFenced(dir)
        // Migrasi rekursif per-file SEKALI (flag): file yang sengaja
        // dihapus user di folder baru tidak dibangkitkan lagi.
        let flag = dir.appendingPathComponent(".ronde31-legacy-migrated")
        // RONDE40_DIR_GATE: copy rekursif di luar fenceLock (panjang),
        // tetapi cek ulang fence+generation sebelum mulai dan per
        // item; fence/generasi berubah = berhenti tanpa menulis
        // flag, migrasi dicoba lagi pada akses berikutnya.
        let migrationGeneration = currentRestoreGeneration
        if !isRestoreFenced, fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: flag.path) {
            if let en = fm.enumerator(at: legacy, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                for case let src as URL in en {
                    if isRestoreFenced
                        || currentRestoreGeneration != migrationGeneration { break }
                    let rel = String(src.path.dropFirst(legacy.path.count + 1))
                    if rel.isEmpty || rel.hasPrefix("..") { continue }
                    let dst = dir.appendingPathComponent(rel)
                    let vals = try? src.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if vals?.isSymbolicLink == true { continue }
                    if vals?.isDirectory == true {
                        createDirIfNotFenced(dst) // RONDE40_DIR_GATE
                    } else if !fm.fileExists(atPath: dst.path) {
                        createDirIfNotFenced(dst.deletingLastPathComponent())
                        if !isRestoreFenced,
                           currentRestoreGeneration == migrationGeneration {
                            try? fm.copyItem(at: src, to: dst)
                        }
                    }
                }
            }
            // RONDE40_DIR_GATE: flag hanya bila migrasi tuntas di
            // generasi yang sama dan tidak fenced.
            if !isRestoreFenced,
               currentRestoreGeneration == migrationGeneration {
                try? Data("ronde31-legacy-migration-done".utf8).write(to: flag, options: [.atomic])
            }
        }
        return dir
    }
    static var chatsDir: URL {
        let dir = root.appendingPathComponent("chats", isDirectory: true)
        createDirIfNotFenced(dir) // RONDE40_DIR_GATE
        return dir
    }
    /// Workspace sandbox untuk tool file agent.
    static var agentWorkspace: URL {
        let dir = root.appendingPathComponent("AgentWorkspace", isDirectory: true)
        createDirIfNotFenced(dir) // RONDE40_DIR_GATE
        return dir
    }
    /// Direktori unduhan Browser Rasa Mises (terbuka langsung di app Files iOS).
    static var downloadsDir: URL {
        let dir = root.appendingPathComponent("Downloads", isDirectory: true)
        createDirIfNotFenced(dir) // RONDE40_DIR_GATE
        return dir
    }
    /// Direktori biner lampiran foto chat (<sha256>.jpg) terpisah dari JSON chat agar ringan & anti-OOM.
    static var chatMediaDir: URL {
        let dir = root.appendingPathComponent("Media", isDirectory: true)
        createDirIfNotFenced(dir) // RONDE40_DIR_GATE
        return dir
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }
    private static var decoder: JSONDecoder {
        // ronde31-persistence-date-fractional-and-plain-iso8601
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let c = try dec.singleValueContainer()
            if let s = try? c.decode(String.self) {
                let frac = ISO8601DateFormatter(); frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                if let v = frac.date(from: s) { return v }
                let plain = ISO8601DateFormatter(); plain.formatOptions = [.withInternetDateTime]
                if let v = plain.date(from: s) { return v }
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "ronde31 tanggal ISO8601 tidak dikenal")
            }
            let n = try c.decode(Double.self)
            return Date(timeIntervalSince1970: abs(n) > 10_000_000_000 ? n / 1000 : n)
        }
        return d
    }

    /// Ronde 17: pintu decode file state milik sendiri, depth <=128
    /// (lebih longgar dari jaringan 64 agar data chat sah tidak
    /// false-reject, tetap menolak file korup/diedit sangat dalam).
    private static func decodeState<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try CappedJSON.decode(type, from: data, using: decoder,
                              maxDepth: JSONDepthGuard.persistenceMaxDepth)
    }

    private struct LossyDecodableItem<Element: Decodable>: Decodable {
        let value: Element?
        init(from decoder: Decoder) throws {
            self.value = try? Element(from: decoder)
        }
    }

    /// Karantina salinan file bila ada record terbuang/gagal total:
    /// `<nama>.corrupt-<timestamp>-<hash8>` di folder yang sama, sekali per isi.
    nonisolated static func quarantineCorrupt(data: Data, sourceURL: URL?, label: String) {
        if isRestoreFenced { return } // RONDE36_RESTORE_FENCE
        // ronde31-lossy-quarantine-corrupt-timestamp
        let dir = sourceURL?.deletingLastPathComponent() ?? root
        let base = sourceURL?.lastPathComponent ?? label
        let hash8 = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
        if let existing = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
           existing.contains(where: { $0.hasPrefix(base + ".corrupt-") && $0.hasSuffix(hash8) }) { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let dst = dir.appendingPathComponent("\(base).corrupt-\(stamp)-\(hash8)")
        writeGate.lock() // RONDE38_FENCE_GATE
        if !isRestoreFenced {
            try? data.write(to: dst, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            // RONDE39_CORRUPT_RETENTION: karantina per base maks 3
            // terbaru (mtime); isi korup yang berubah tiap save tidak
            // lagi menumpuk tanpa batas (s.d. 32MB per file).
            let fm = FileManager.default
            if let names = try? fm.contentsOfDirectory(atPath: dir.path) {
                let quarantined = names
                    .filter { $0.hasPrefix(base + ".corrupt-") }
                    .map { name -> (String, Date) in
                        let attrs = try? fm.attributesOfItem(
                            atPath: dir.appendingPathComponent(name).path)
                        return (name, (attrs?[.modificationDate] as? Date) ?? .distantPast)
                    }
                    .sorted { $0.1 > $1.1 }
                for (name, _) in quarantined.dropFirst(3) {
                    try? fm.removeItem(at: dir.appendingPathComponent(name))
                }
            }
        }
        writeGate.unlock()
        NSLog("PersistenceStore: karantina ronde31-lossy-quarantine %@ -> %@", base, dst.lastPathComponent)
    }

    /// Decoding defensif per-record: 1 elemen korup dilewati tanpa merusak sisa koleksi.
    nonisolated static func decodeArrayDefensively<T: Decodable>(_ type: T.Type, from data: Data,
                                                                  sourceURL: URL? = nil) -> [T]? {
        let localDec = decoder
        if let exact = try? CappedJSON.decode([T].self, from: data, using: localDec,
                                              maxDepth: JSONDepthGuard.persistenceMaxDepth) {
            return exact
        }
        if let wrapped = try? CappedJSON.decode([LossyDecodableItem<T>].self, from: data,
                                                using: localDec,
                                                maxDepth: JSONDepthGuard.persistenceMaxDepth) {
            let kept = wrapped.compactMap(\.value)
            if kept.count < wrapped.count {
                quarantineCorrupt(data: data, sourceURL: sourceURL, label: "array.json")
            }
            return kept
        }
        quarantineCorrupt(data: data, sourceURL: sourceURL, label: "array.json")
        return nil
    }

    /// Ronde 30 (B8): jalur simpan yang melaporkan hasil. Gagal =
    /// false + NSLog terang; TIDAK ada fallback tulis tanpa proteksi
    /// (downgrade diam-diam dilarang untuk file state).
    /// RONDE39_CAP_TULIS_BACA: maxBytes = cap BACA store tujuan.
    /// Default kelas state 32MB; store kecil (journal/checkpoint/
    /// draft/history 8MB) wajib meneruskan smallJSONMaxBytes agar
    /// file yang sah ditulis tidak ditolak total saat dibaca lalu
    /// ditimpa RMW berikutnya.
    @discardableResult
    nonisolated static func saveDataReporting(_ data: Data, to url: URL,
                                              keepBackup: Bool = false,
                                              maxBytes: Int = CappedFile.stateJSONMaxBytes) -> Bool {
        writeGate.lock(); defer { writeGate.unlock() } // RONDE38_FENCE_GATE
        if isRestoreFenced { // RONDE36_RESTORE_FENCE
            NSLog("PersistenceStore: RESTORE_FENCE_DROP %@",
                  url.lastPathComponent)
            return false
        }
        // ronde31-save-over-read-cap-rejected + RONDE39_CAP_TULIS_BACA:
        // jangan tulis JSON melebihi cap baca store-nya; file lama utuh.
        if url.pathExtension.lowercased() == "json", data.count > maxBytes {
            NSLog("PersistenceStore: ronde31-save-over-read-cap-rejected %@ %d byte > cap %d",
                  url.lastPathComponent, data.count, maxBytes)
            return false
        }
        let fm = FileManager.default
        if keepBackup, fm.fileExists(atPath: url.path),
           let prevSize = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize,
           prevSize > 2 {
            let bakURL = url.appendingPathExtension("bak")
            // Ronde 26: .bak sehat tidak ditimpa byte yang gagal parse
            // JSON (file rusak tidak menghancurkan cadangan terakhir).
            if let prevData = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
               // RONDE40_JSON_DEPTH: file state sendiri = persistenceMaxDepth.
               (try? CappedJSON.parseObject(with: prevData,
                                            options: [.allowFragments],
                                            maxDepth: JSONDepthGuard.persistenceMaxDepth)) != nil {
                try? prevData.write(to: bakURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            NSLog("PersistenceStore.saveDataReporting gagal %@ : %@",
                  url.lastPathComponent, String(describing: error))
            return false
        }
    }

    /// Wrapper signature lama; semua pemanggil lama ikut jalur
    /// saveDataReporting (tanpa fallback downgrade proteksi).
    @discardableResult
    nonisolated static func writeProtectedAtomic(_ data: Data, to url: URL, keepBackup: Bool = false,
                                                 maxBytes: Int = CappedFile.stateJSONMaxBytes) -> Bool {
        saveDataReporting(data, to: url, keepBackup: keepBackup, maxBytes: maxBytes)
    }

    /// RONDE37_BUNDLE_RESTORE_ROLLBACK: varian strict untuk restore
    /// bundle — encode melebihi cap = gagal terang, TIDAK dipangkas
    /// diam-diam seperti encodeCappedArray.
    nonisolated static func encodeArrayStrict<T: Encodable>(_ items: [T], label: String, maxBytes: Int = CappedFile.stateJSONMaxBytes) -> Data? {
        guard let data = try? encoder.encode(items) else { return nil }
        guard data.count <= maxBytes else {
            NSLog("PersistenceStore: RONDE37 strict encode %@ %d byte > cap %d, ditolak utuh",
                  label, data.count, maxBytes)
            return nil
        }
        return data
    }

    /// Encode array dengan pangkas terang agar muat cap baca.
    /// RONDE55_CAPPED_ARRAY_BINARY: binary search prefix terbesar yang
    /// muat (halving lama membuang 50% padahal cukup buang sedikit);
    /// satu item tunggal > cap = gagal terang nil, BUKAN [] sukses
    /// yang menghapus seluruh koleksi dari disk diam-diam.
    /// RONDE56_CAPPED_KEEP_SUFFIX: koleksi append-order (terbaru di
    /// ekor) wajib keep .suffix; prefix membuang yang terbaru.
    enum CappedKeep56 { case prefix, suffix }

    nonisolated static func encodeCappedArray<T: Encodable>(_ items: [T], label: String, maxBytes: Int = CappedFile.stateJSONMaxBytes, requireAll: Bool = false, keep: CappedKeep56 = .prefix) -> Data? {
        guard let full = try? encoder.encode(items) else { return nil }
        if full.count <= maxBytes { return full }
        // RONDE56_CAPPED_REQUIRE_ALL: koleksi yang tidak boleh
        // kehilangan item diam-diam (outbox/jurnal submit) gagal
        // terang utuh, pemanggil rollback + banner.
        if requireAll {
            NSLog("PersistenceStore: RONDE56_CAPPED_REQUIRE_ALL %@ %d byte > cap %d, ditolak utuh",
                  label, full.count, maxBytes)
            return nil
        }
        guard items.count > 1 else {
            NSLog("PersistenceStore: RONDE55_CAPPED_ARRAY_BINARY %@ 1 item %d byte > cap %d, gagal terang",
                  label, full.count, maxBytes)
            return nil
        }
        var lo = 1
        var hi = items.count - 1
        var best: Data? = nil
        while lo <= hi {
            let mid = (lo + hi) / 2
            let slice56 = keep == .prefix
                ? Array(items.prefix(mid)) : Array(items.suffix(mid)) // RONDE56_CAPPED_KEEP_SUFFIX
            guard let data = try? encoder.encode(slice56) else { return nil }
            if data.count <= maxBytes {
                best = data
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        guard let best else {
            NSLog("PersistenceStore: RONDE55_CAPPED_ARRAY_BINARY %@ item pertama saja > cap %d, gagal terang",
                  label, maxBytes)
            return nil
        }
        NSLog("PersistenceStore: RONDE55_CAPPED_ARRAY_BINARY %@ %d item -> prefix muat cap %d",
              label, items.count, maxBytes)
        return best
    }

    /// RONDE37_ATTACHMENT_VERIFY: nil bila file tidak terbukti ada
    /// (fence restore/disk penuh) — pemanggil TIDAK boleh membuang
    /// imageBase64 / memakai referensi media menggantung.
    static func saveChatAttachmentImage(_ jpegData: Data) -> (fileName: String, width: Int, height: Int)? {
        let hashHex = SHA256.hash(data: jpegData).map { String(format: "%02x", $0) }.joined()
        let fileName = "\(hashHex).jpg"
        let dest = chatMediaDir.appendingPathComponent(fileName)
        // RONDE38_ATTACHMENT_CONTENT_VERIFY: file pra-ada 0-byte/korup/
        // symlink di path hash tidak boleh diterima sebagai sukses
        // (b64 dibuang pemanggil = foto rusak permanen). Nama file =
        // sha256 isi, jadi ukuran wajib persis; mismatch = tulis ulang
        // atomik (rename mengganti symlink itu sendiri, bukan targetnya).
        func destMatches() -> Bool {
            guard let v = try? dest.resourceValues(forKeys: [
                    .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            else { return false }
            return v.isRegularFile == true && v.isSymbolicLink != true
                && v.fileSize == jpegData.count
        }
        if !destMatches() {
            writeProtectedAtomic(jpegData, to: dest)
        }
        guard destMatches() else {
            NSLog("PersistenceStore: RONDE38_ATTACHMENT_CONTENT_VERIFY gagal tertulis %@", fileName)
            return nil
        }
        var w = 0
        var h = 0
        if let src = CGImageSourceCreateWithData(jpegData as CFData, nil),
           let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
            w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        }
        return (fileName, w, h)
    }

    static func loadChatMediaData(fileName: String) -> Data? {
        let safe = (fileName as NSString).lastPathComponent
        guard !safe.isEmpty, safe != ".", safe != ".." else { return nil }
        let url = chatMediaDir.appendingPathComponent(safe)
        return try? CappedFile.data(at: url, maxBytes: CappedFile.mediaMaxBytes)
    }

    private static func externalizeChatImages(_ chat: Chat) -> Chat {
        var copy = chat
        for mIdx in copy.messages.indices where !copy.messages[mIdx].attachments.isEmpty {
            for aIdx in copy.messages[mIdx].attachments.indices {
                var att = copy.messages[mIdx].attachments[aIdx]
                if att.kind == "image",
                   let b64 = att.imageBase64, !b64.isEmpty,
                   let imgData = CappedBase64.decode(b64, maxDecodedBytes: CappedBase64.mediaMaxBytes) {
                    // RONDE37_ATTACHMENT_VERIFY: gagal = b64 dipertahankan.
                    guard let saved = saveChatAttachmentImage(imgData) else { continue }
                    att.mediaFileName = saved.fileName
                    if saved.width > 0 { att.pixelWidth = saved.width }
                    if saved.height > 0 { att.pixelHeight = saved.height }
                    att.imageBase64 = nil
                    copy.messages[mIdx].attachments[aIdx] = att
                }
            }
        }
        return copy
    }

    static func loadSettings() -> AppSettings {
        let url = root.appendingPathComponent("settings.json")
        if let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
           let s = try? decodeState(AppSettings.self, from: data) {
            return s
        }
        // Ronde 26: settings rusak dikarantina .corrupt (sekali, tidak
        // menimpa karantina lama) sebelum fallback .bak/default.
        let corruptURL = url.appendingPathExtension("corrupt")
        // RONDE40_LOAD_NO_MUTATE_FENCED: loadSettings tidak menulis
        // salinan .corrupt ke root yang sedang di-swap restore.
        if !isRestoreFenced,
           FileManager.default.fileExists(atPath: url.path),
           !FileManager.default.fileExists(atPath: corruptURL.path) {
            try? FileManager.default.copyItem(at: url, to: corruptURL)
        }
        let bakURL = url.appendingPathExtension("bak")
        if let bakData = try? CappedFile.data(at: bakURL, maxBytes: CappedFile.stateJSONMaxBytes),
           let recovered = try? decodeState(AppSettings.self, from: bakData) {
            writeProtectedAtomic(bakData, to: url)
            return recovered
        }
        return AppSettings()
    }

    /// RONDE54_RESTORE_SETTINGS_DURABLE: pemilik fence restore boleh
    /// menulis settings TERSANITASI sebelum commit; token asing/stale
    /// ditolak. Tanpa ini sanitasi hanya di memori sampai fence lepas
    /// dan crash di antaranya membangkitkan settings mentah restore.
    @discardableResult
    nonisolated static func saveSettingsAsRestoreOwner54(
        _ settings: AppSettings, token: RestoreFenceToken?) -> Bool {
        guard let token else { return false }
        guard let data = try? encoder.encode(settings),
              data.count <= CappedFile.stateJSONMaxBytes else {
            NSLog("PersistenceStore: RONDE54 settings tersanitasi gagal encode/melebihi cap")
            return false
        }
        let url = rootURLWithoutCreating.appendingPathComponent("settings.json")
        writeGate.lock(); defer { writeGate.unlock() }
        fenceLock.lock()
        let owns = _fenceOwners.contains(token)
        fenceLock.unlock()
        guard owns else { return false }
        do {
            try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            NSLog("PersistenceStore: RONDE54 tulis settings tersanitasi gagal %@",
                  String(describing: error))
            return false
        }
    }

    @discardableResult
    static func saveSettings(_ settings: AppSettings) -> Bool {
        let url = root.appendingPathComponent("settings.json")
        if let data = try? encoder.encode(settings) {
            if !saveDataReporting(data, to: url, keepBackup: true) {
                NSLog("PersistenceStore: ronde31-save-settings-rejected-or-failed (cap/gagal tulis), file lama utuh")
                return false
            }
            return true
        } else {
            NSLog("PersistenceStore: saveSettings gagal encode")
            return false
        }
    }

    nonisolated static func loadChats() -> [Chat] {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: chatsDir, includingPropertiesForKeys: nil) else { return [] }
        var chats: [Chat] = []
        for f in files where f.pathExtension == "json" {
            let rawData = try? CappedFile.data(at: f, maxBytes: CappedFile.stateJSONMaxBytes)
            if let data = rawData,
               let chat = try? decodeState(Chat.self, from: data) {
                if chat.messages.isEmpty {
                    // Migrasi v2: bersihkan chat 0 pesan yang menumpuk di v1.
                    // RONDE40_LOAD_NO_MUTATE_FENCED: saat fence, load
                    // murni baca — chat 0-pesan hasil restore tidak
                    // dihapus di tengah swap.
                    if !isRestoreFenced { try? fm.removeItem(at: f) }
                } else {
                    let hasInlineB64 = chat.messages.contains { m in
                        m.attachments.contains { $0.kind == "image" && !($0.imageBase64 ?? "").isEmpty }
                    }
                    if hasInlineB64 {
                        let slimmed = externalizeChatImages(chat)
                        saveChat(slimmed)
                        chats.append(slimmed)
                    } else {
                        chats.append(chat)
                    }
                }
            } else if let data = rawData {
                // ronde31-chat-file-quarantine-on-decode-fail
                quarantineCorrupt(data: data, sourceURL: f, label: f.lastPathComponent)
            }
        }
        // ronde31-duplicate-chat-id-keep-latest-updated
        var byID: [UUID: Chat] = [:]
        for chat in chats {
            if let prev = byID[chat.id], prev.updatedAt >= chat.updatedAt { continue }
            byID[chat.id] = chat
        }
        return byID.values.sorted { $0.updatedAt > $1.updatedAt }
    }

    @discardableResult
    static func saveChat(_ chat: Chat) -> Bool {
        // Invarian v2: chat 0 pesan tidak pernah disimpan ke disk
        guard !chat.messages.isEmpty else {
            return deleteChat(id: chat.id)
        }
        let slimmed = externalizeChatImages(chat)
        let url = chatsDir.appendingPathComponent("\(slimmed.id.uuidString).json")
        if let data = try? encoder.encode(slimmed) {
            if !saveDataReporting(data, to: url) {
                NSLog("PersistenceStore: ronde31-save-chat-rejected-or-failed (cap/gagal tulis), file lama utuh")
                return false
            }
            return true
        } else {
            NSLog("PersistenceStore: saveChat gagal encode")
            return false
        }
    }

    @discardableResult
    static func deleteChat(id: UUID) -> Bool {
        let url = chatsDir.appendingPathComponent("\(id.uuidString).json")
        return removeItemIfNotFenced(url) // RONDE38_FENCE_GATE
    }

    static func saveMediaImage(_ data: Data, fileName: String) -> String? {
        // Ronde 24: nama satu komponen aman + parent == root (anti traversal).
        guard ThemeSecurityPolicy.isSafeMediaFileName(fileName),
              root.appendingPathComponent(fileName).standardizedFileURL
                  .deletingLastPathComponent().path == root.standardizedFileURL.path
        else { return nil }
        // Ronde 16: hasil re-encode ber-downsample wajib <=16MB + ruang bebas.
        guard data.count <= DiskGuard.mediaMaxBytes,
              DiskGuard.hasFree(neededBytes: Int64(data.count)) else { return nil }
        let url = root.appendingPathComponent(fileName)
        // Ronde 30 (B8): tanpa fallback downgrade proteksi; gagal
        // terang (nil + NSLog), pemanggil sudah menangani nil.
        if saveDataReporting(data, to: url) {
            return fileName
        }
        NSLog("PersistenceStore: saveMediaImage gagal tertulis")
        return nil
    }

    static func loadMediaImage(fileName: String) -> UIImage? {
        // Ronde 24: tolak traversal/symlink sebelum decode apa pun.
        guard ThemeSecurityPolicy.isSafeMediaFileName(fileName) else { return nil }
        let url = root.appendingPathComponent(fileName)
        guard url.standardizedFileURL.deletingLastPathComponent().path
                == root.standardizedFileURL.path,
              (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true
        else { return nil }
        // Ronde 17: decode langsung dari URL (ImageIO mmap/stream),
        // tanpa memuat file utuh ke Data; cap 32MB + anti-symlink +
        // header bomb sama seperti CappedImage.decode.
        return CappedImage.decodeFile(at: url, maxPixelSize: CappedImage.chatMediaMaxPixel,
                                      maxFileBytes: CappedFile.mediaMaxBytes)
    }

    /// Ronde 24: file media lokal sah = nama aman + reguler + bukan symlink.
    static func mediaImageExists(fileName: String) -> Bool {
        guard ThemeSecurityPolicy.isSafeMediaFileName(fileName) else { return false }
        let url = root.appendingPathComponent(fileName)
        guard url.standardizedFileURL.deletingLastPathComponent().path
                == root.standardizedFileURL.path,
              let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        else { return false }
        return v.isRegularFile == true && v.isSymbolicLink != true
    }

    static func loadMCPAudit() -> [MCPAuditEntry] {
        let url = root.appendingPathComponent("mcp_audit.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(MCPAuditEntry.self, from: data, sourceURL: url) else { return [] }
        // RONDE60_MCP_AUDIT_CAPS: sanitasi ingress restore/file lama
        // sama seperti recordAudit; maks 300 entri terbaru.
        return Array(list.prefix(300)).map { e in
            var c = e
            c.source = capUTF8(e.source, maxBytes: 128)
            c.toolName = capUTF8(e.toolName, maxBytes: 128)
            c.argsPreview = capUTF8(e.argsPreview, maxBytes: 512)
            c.decision = capUTF8(e.decision, maxBytes: 64)
            return c
        }
    }

    /// RONDE39_SAVE_BOOL: hasil dilaporkan; encode/tulis gagal = false.
    @discardableResult
    static func saveMCPAudit(_ entries: [MCPAuditEntry]) -> Bool {
        let url = root.appendingPathComponent("mcp_audit.json")
        guard let data = encodeCappedArray(entries, label: "mcp_audit") else {
            NSLog("PersistenceStore: saveMCPAudit gagal encode")
            return false
        }
        return writeProtectedAtomic(data, to: url)
    }

    // MARK: - v3 Persistence (Memori 5 Lapis, Outbox Offline, Evaluasi & Proposal, Full Backup)

    static func loadMemoriesV3() -> [MemoryItem] {
        let url = root.appendingPathComponent("memories_v3.json")
        if let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
           let items = decodeArrayDefensively(MemoryItem.self, from: data, sourceURL: url) {
            return dedupeMemories(items)
        }
        let bakURL = url.appendingPathExtension("bak")
        if let bakData = try? CappedFile.data(at: bakURL, maxBytes: CappedFile.stateJSONMaxBytes),
           let recovered = decodeArrayDefensively(MemoryItem.self, from: bakData, sourceURL: bakURL) {
            writeProtectedAtomic(bakData, to: url)
            return dedupeMemories(recovered)
        }
        return []
    }

    /// ronde31-duplicate-memory-id-keep-latest-updated
    nonisolated static func dedupeMemories(_ items: [MemoryItem]) -> [MemoryItem] {
        var byID: [UUID: MemoryItem] = [:]; var order: [UUID] = []
        for item in items {
            if let prev = byID[item.id] {
                if item.updatedAt > prev.updatedAt {
                    var kept156 = item
                    // Ronde156 dedupe tidak menurunkan sensitivitas.
                    let rank156: (PrivacyLevel) -> Int = {
                        $0 == .secret ? 2 : $0 == .personal ? 1 : 0
                    }
                    if rank156(prev.sensitivity) > rank156(item.sensitivity) {
                        kept156.sensitivity = prev.sensitivity
                    }
                    byID[item.id] = kept156
                }
            } else { byID[item.id] = item; order.append(item.id) }
        }
        return order.compactMap { byID[$0] }
    }

    /// RONDE59_MEMORY_INGRESS_CAPS: cap ronde58 (total 2.000, per
    /// item 16 KB, label sumber 128 byte) ditegakkan di semua pintu
    /// masuk eksternal (sync PC, bundle, restore Drive) sebagai
    /// tolak-terang, bukan truncasi senyap. State beracun tidak lagi
    /// bisa membuat save requireAll gagal selamanya.
    nonisolated static func memoryIngressValid59(_ items: [MemoryItem]) -> Bool {
        items.count <= 2_000 && items.allSatisfy {
            $0.content.utf8.count <= 16_384 && $0.sourceRef.utf8.count <= 128
        }
    }

    /// RONDE62_CHAT_INGRESS_CAPS: cap hitungan chat/pesan bundle.
    /// Cap byte 64 MB saja tidak cukup: decode Chat/Message
    /// serba-default membuat {} elemen sah (~21 jt elemen/64 MB).
    /// Tolak terang sebelum checksum/sort/commit; tanpa truncasi.
    nonisolated static func chatIngressValid62(_ chats: [Chat]) -> Bool {
        guard chats.count <= 5_000 else { return false }
        var total62 = 0
        for chat in chats {
            guard chat.messages.count <= 20_000 else { return false }
            total62 += chat.messages.count
            guard total62 <= 200_000 else { return false }
        }
        return true
    }

    @discardableResult
    static func saveMemoriesV3(_ items: [MemoryItem], strict: Bool = false) -> Bool {
        let url = root.appendingPathComponent("memories_v3.json")
        let encoded = strict
            ? encodeArrayStrict(items, label: "memories_v3")
            : encodeCappedArray(items, label: "memories_v3", requireAll: true) // RONDE57_MEMORIES_REQUIRE_ALL: newest-first, prefix membuang pinned tertua diam-diam; gagal terang + banner pemanggil
        if let data = encoded {
            if !saveDataReporting(data, to: url, keepBackup: true) {
                NSLog("PersistenceStore: saveMemoriesV3 gagal tertulis")
                return false
            }
            return true
        } else {
            NSLog("PersistenceStore: saveMemoriesV3 gagal encode")
            return false
        }
    }

    static func loadOutbox() -> [OutboxItem] {
        let url = root.appendingPathComponent("outbox.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let items = decodeArrayDefensively(OutboxItem.self, from: data, sourceURL: url) else { return [] }
        // ronde31-duplicate-outbox-id-keep-latest
        var byID: [UUID: OutboxItem] = [:]; var order: [UUID] = []
        for item in items {
            if let prev = byID[item.id] {
                if item.createdAt > prev.createdAt { byID[item.id] = item }
            } else { byID[item.id] = item; order.append(item.id) }
        }
        return order.compactMap { byID[$0] }
    }

    @discardableResult
    static func saveOutbox(_ items: [OutboxItem], strict: Bool = false) -> Bool {
        let url = root.appendingPathComponent("outbox.json")
        let encoded = strict
            ? encodeArrayStrict(items, label: "outbox")
            : encodeCappedArray(items, label: "outbox", requireAll: true) // RONDE56_OUTBOX_REQUIRE_ALL
        guard let data = encoded else { return false }
        return writeProtectedAtomic(data, to: url)
    }

    static func loadEvalLogs() -> [EvalLogEntry] {
        let url = root.appendingPathComponent("eval_logs.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(EvalLogEntry.self, from: data, sourceURL: url) else { return [] }
        return list
    }

    @discardableResult
    static func saveEvalLogs(_ entries: [EvalLogEntry], strict: Bool = false) -> Bool {
        let url = root.appendingPathComponent("eval_logs.json")
        let encoded = strict
            ? encodeArrayStrict(entries, label: "eval_logs")
            : encodeCappedArray(entries, label: "eval_logs")
        guard let data = encoded else { return false }
        return writeProtectedAtomic(data, to: url)
    }

    static func loadProposals() -> [ImprovementProposal] {
        let url = root.appendingPathComponent("eval_proposals.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(ImprovementProposal.self, from: data, sourceURL: url) else { return [] }
        return list
    }

    @discardableResult
    static func saveProposals(_ list: [ImprovementProposal], strict: Bool = false) -> Bool {
        let url = root.appendingPathComponent("eval_proposals.json")
        let encoded = strict
            ? encodeArrayStrict(list, label: "eval_proposals")
            : encodeCappedArray(list, label: "eval_proposals")
        guard let data = encoded else { return false }
        return writeProtectedAtomic(data, to: url)
    }

    /// Redaksi secret plaintext untuk export tak terenkripsi; salinan saja,
    /// settings lokal pemanggil tidak diubah.
    nonisolated static func redactedSettingsForExport(_ settings: AppSettings) -> AppSettings {
        // ronde31-export-redact-plaintext-secrets
        var s = settings
        s.customHeadersJSON = "{}"
        s.extraBodyJSON = "{}"
        s.advanced.searchEndpoint = ""
        s.mcpServer.relayWebSocketURL = ""
        s.mcpServer.relayEnabled = false
        s.web3Wallet.customRPCByChain = [:]
        s.web3Wallet.misesCloudURL = ""
        s.customMarketplaceURL = ""
        for i in s.connectors.indices { s.connectors[i].headersJSON = "{}" }
        func stripQuery(_ raw: String) -> String {
            guard var c = URLComponents(string: raw) else { return raw }
            c.query = nil; c.fragment = nil; c.user = nil; c.password = nil
            // RONDE55_WEBHOOK_REDACT: token webhook Discord/Slack hidup
            // di path (.../webhooks/<id>/<token>, .../services/.../<token>),
            // bukan query; segmen terakhir diganti sentinel.
            let path55 = c.path
            if path55.contains("/webhooks/") || path55.contains("/services/") {
                var segments55 = path55.split(separator: "/").map(String.init)
                if segments55.count >= 2 {
                    segments55[segments55.count - 1] = "{{ SECRET : ••• }}"
                    c.path = "/" + segments55.joined(separator: "/")
                }
            }
            return c.string ?? raw
        }
        for i in s.connectors.indices {
            s.connectors[i].baseURL = stripQuery(s.connectors[i].baseURL)
        }
        for i in s.profiles.indices { s.profiles[i].baseURL = stripQuery(s.profiles[i].baseURL) }
        for i in s.freeModels.indices { s.freeModels[i].baseURL = stripQuery(s.freeModels[i].baseURL) }
        return s
    }

    // RONDE42_FULL_BUNDLE_CHECKSUM: format manifest bundle penuh.
    private static let fullBundleFormat = "bays-full-bundle-v1"

    /// RONDE42_FULL_BUNDLE_CHECKSUM: SHA-256 atas bundle kanonik
    /// (sortedKeys+ISO8601) dengan manifest/checksum dikosongkan.
    private static func fullBundleChecksumHex(
        _ bundle: FullAppBackupBundle) -> String? {
        var payload = bundle
        payload.fullBundleManifest = nil
        payload.fullBundleChecksum = nil
        let canonical = JSONEncoder()
        canonical.outputFormatting = [.sortedKeys]
        canonical.dateEncodingStrategy = .iso8601
        guard let data = try? canonical.encode(payload) else { return nil }
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    static func exportFullBundle(_ bundle: FullAppBackupBundle) -> Data? {
        // RONDE62_CHAT_INGRESS_CAPS: export tidak boleh menghasilkan
        // bundle yang restore-nya sendiri tolak.
        guard chatIngressValid62(bundle.chats),
              bundle.evalLogs.count <= 5_000,
              bundle.proposals.count <= 5_000,
              bundle.outbox.count <= 5_000 else {
            NSLog("PersistenceStore: RONDE62_CHAT_INGRESS_CAPS exportFullBundle melebihi cap hitungan, ditolak")
            return nil
        }
        // ronde31-export-bundle-redact-unless-vault: PersistenceStore tidak
        // tahu enkripsi pemanggil; bundle bervault (jalur terenkripsi
        // bersecret) utuh, selain itu diredaksi agar export plaintext aman.
        var copy = bundle
        if copy.keychainVault == nil {
            copy.settings = redactedSettingsForExport(copy.settings)
        }
        // RONDE42_FULL_BUNDLE_CHECKSUM: normalisasi round-trip dulu
        // (clamp/default/lossy decode tercermin di isi DAN checksum,
        // pola ronde41 exportAll); gagal = nil terang, bukan bundle
        // tanpa checksum diam-diam.
        copy.fullBundleManifest = nil
        copy.fullBundleChecksum = nil
        guard let rawData = try? encoder.encode(copy),
              var payload = try? decodeState(
                  FullAppBackupBundle.self, from: rawData),
              let checksum = fullBundleChecksumHex(payload) else {
            NSLog("PersistenceStore: RONDE42_FULL_BUNDLE_CHECKSUM exportFullBundle gagal normalisasi/checksum")
            return nil
        }
        payload.fullBundleManifest = FullBundleManifest(
            format: fullBundleFormat,
            schemaVersion: payload.schemaVersion,
            chatCount: payload.chats.count,
            messageCount: payload.chats.reduce(0) { $0 + $1.messages.count },
            memoryCount: payload.memories.count,
            evalLogCount: payload.evalLogs.count,
            proposalCount: payload.proposals.count,
            outboxCount: payload.outbox.count,
            hasKeychainVault: payload.keychainVault != nil,
            checksumAlgorithm: "SHA-256")
        payload.fullBundleChecksum = checksum
        guard let data62 = try? encoder.encode(payload),
              data62.count <= CappedFile.importBundleMaxBytes else {
            NSLog("PersistenceStore: RONDE62_CHAT_INGRESS_CAPS exportFullBundle melebihi cap byte impor, ditolak")
            return nil
        }
        return data62
    }

    /// Versi schema teratas bundle/settings bila terbaca dari JSON mentah.
    nonisolated static func declaredSchemaVersion(data: Data) -> Int? {
        // RONDE40_JSON_DEPTH: bundle/settings state = maxDepth 128
        // (= JSONDepthGuard.persistenceMaxDepth), bukan cap jaringan 64.
        guard let obj = (try? CappedJSON.parseObject(with: data, maxDepth: 128)) as? [String: Any] else { return nil }
        if let v = obj["schemaVersion"] as? NSNumber { return v.intValue }
        if let settings = obj["settings"] as? [String: Any],
           let v = settings["schemaVersion"] as? NSNumber { return v.intValue }
        return nil
    }
    static let supportedSchemaVersion = 3

    static func importFullBundle(data: Data) -> FullAppBackupBundle? {
        // ronde31-import-schema-too-new-rejected: tolak terang, data lokal tak berubah.
        if let v = declaredSchemaVersion(data: data), v > supportedSchemaVersion {
            NSLog("PersistenceStore: ronde31-import-schema-too-new-rejected schemaVersion=%d > %d", v, supportedSchemaVersion)
            return nil
        }
        // RONDE42_FULL_BUNDLE_CHECKSUM: kunci manifest/checksum di
        // JSON mentah = bundle berintegritas; verifikasi gagal
        // TIDAK boleh jatuh ke fallback importAll legacy di bawah
        // (settings+chats bundle penuh yang diedit akan lolos).
        let rawObj = (try? CappedJSON.parseObject(
            with: data, maxDepth: 128)) as? [String: Any]
        let declaresIntegrity = rawObj?["fullBundleManifest"] != nil
            || rawObj?["fullBundleChecksum"] != nil
        if var full = try? decodeState(FullAppBackupBundle.self, from: data) {
            if full.schemaVersion > supportedSchemaVersion { return nil }
            // RONDE62_CHAT_INGRESS_CAPS: sebelum checksum kanonik
            // (re-encode menggandakan memori) dan sort.
            guard chatIngressValid62(full.chats),
                  full.evalLogs.count <= 5_000,
                  full.proposals.count <= 5_000,
                  full.outbox.count <= 5_000 else {
                NSLog("PersistenceStore: RONDE62_CHAT_INGRESS_CAPS bundle melebihi cap hitungan, ditolak")
                return nil
            }
            if declaresIntegrity
                || full.fullBundleManifest != nil
                || full.fullBundleChecksum != nil {
                // Tepat satu ada / manifest malformed / mismatch
                // apa pun = nil terang, data lokal pemanggil utuh.
                guard let manifest = full.fullBundleManifest,
                      let stored = full.fullBundleChecksum,
                      stored.count == 64,
                      stored.allSatisfy({ $0.isHexDigit }),
                      manifest.format == fullBundleFormat,
                      manifest.checksumAlgorithm == "SHA-256",
                      manifest.schemaVersion == full.schemaVersion,
                      manifest.schemaVersion <= supportedSchemaVersion,
                      manifest.chatCount == full.chats.count,
                      manifest.messageCount == full.chats.reduce(
                          0, { $0 + $1.messages.count }),
                      manifest.memoryCount == full.memories.count,
                      manifest.evalLogCount == full.evalLogs.count,
                      manifest.proposalCount == full.proposals.count,
                      manifest.outboxCount == full.outbox.count,
                      manifest.hasKeychainVault
                          == (full.keychainVault != nil),
                      let computed = fullBundleChecksumHex(full),
                      stored.lowercased() == computed else {
                    NSLog("PersistenceStore: RONDE42_FULL_BUNDLE_CHECKSUM importFullBundle checksum/manifest mismatch, ditolak")
                    return nil
                }
            } else {
                // Bundle lama tanpa keduanya: legacy diterima agar
                // cadangan lama Bayu tidak terkunci.
                NSLog("PersistenceStore: RONDE42_FULL_BUNDLE_CHECKSUM importFullBundle legacy tanpa checksum diterima")
            }
            var byID: [UUID: Chat] = [:]
            for chat in full.chats {
                if let prev = byID[chat.id], prev.updatedAt >= chat.updatedAt { continue }
                byID[chat.id] = chat
            }
            full.chats = byID.values.sorted { $0.updatedAt > $1.updatedAt }
            full.memories = dedupeMemories(full.memories)
            // RONDE59_MEMORY_INGRESS_CAPS
            guard memoryIngressValid59(full.memories) else {
                NSLog("PersistenceStore: RONDE59_MEMORY_INGRESS_CAPS bundle memori melebihi cap, ditolak")
                return nil
            }
            return full
        }
        // RONDE42_FULL_BUNDLE_CHECKSUM: bundle berintegritas yang
        // gagal decode penuh ditolak, bukan diturunkan ke legacy.
        if declaresIntegrity {
            NSLog("PersistenceStore: RONDE42_FULL_BUNDLE_CHECKSUM bundle berintegritas gagal decode, ditolak tanpa fallback")
            return nil
        }
        // Fallback kompatibilitas file backup v1/v2 lama
        if let (legacySettings, legacyChats) = importAll(data: data) {
            let migratedMems = legacySettings.memories.map {
                MemoryItem(category: .fact, content: $0, sensitivity: PhysicalAndSecurityGovernor.containsRawSecret($0) ? .secret : .personal, sourceRef: "import-v1")
            }
            // RONDE59_MEMORY_INGRESS_CAPS
            guard memoryIngressValid59(migratedMems) else { return nil }
            return FullAppBackupBundle(
                settings: legacySettings,
                chats: legacyChats,
                memories: migratedMems,
                evalLogs: [],
                proposals: [],
                outbox: []
            )
        }
        return nil
    }

    // ronde41_01_export_all_manifest_checksum: bundle satu-file
    // exportAll kini membawa manifest kecil + checksum SHA-256 di
    // level atas (kunci baru diabaikan importer lama). Bundle lama
    // tanpa keduanya tetap diterima sebagai legacy di importAll.
    private struct ExportAllPayload: Codable {
        var settings: AppSettings
        var chats: [Chat]
        var exportedAt: Date
    }
    private struct ExportAllManifest: Codable {
        var format: String
        var schemaVersion: Int
        var chatCount: Int
        var messageCount: Int
        var checksumAlgorithm: String
    }
    private struct ExportAllBundle: Codable {
        var settings: AppSettings
        var chats: [Chat]
        var exportedAt: Date?
        var manifest: ExportAllManifest?
        var checksum: String?
    }
    private static let exportAllFormat = "bays-export-all-v1"

    // ronde41_02_export_all_canonical_checksum: checksum atas payload
    // kanonik (settings+chats+exportedAt saja, tanpa manifest/
    // checksum) yang di-encode sortedKeys + ISO8601 tanpa pretty,
    // pola hex SHA256 sama seperti bundleJournalHash.
    private static func exportAllChecksumHex(_ payload: ExportAllPayload) -> String? {
        let canonical = JSONEncoder()
        canonical.outputFormatting = [.sortedKeys]
        canonical.dateEncodingStrategy = .iso8601
        guard let data = try? canonical.encode(payload) else { return nil }
        return SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
    }

    static func exportAll(settings: AppSettings, chats: [Chat]) -> Data? {
        // RONDE62_CHAT_INGRESS_CAPS
        guard chatIngressValid62(chats) else {
            NSLog("PersistenceStore: RONDE62_CHAT_INGRESS_CAPS exportAll melebihi cap hitungan, ditolak")
            return nil
        }
        // ronde31-export-all-redacted-plaintext
        // ronde41_03_export_all_embed_manifest_checksum: payload
        // dinormalisasi round-trip encode->decode dulu agar clamp/
        // default decode (schemaVersion, tanggal ISO8601, dll) sudah
        // tercermin di isi bundle DAN di checksum; tanpa ini export
        // sendiri bisa mismatch saat diimpor ulang. Gagal normalisasi
        // = nil terang, bukan bundle tanpa checksum diam-diam.
        let raw = ExportAllPayload(settings: redactedSettingsForExport(settings),
                                   chats: chats, exportedAt: Date())
        guard let rawData = try? encoder.encode(raw),
              let payload = try? decodeState(ExportAllPayload.self, from: rawData),
              let checksum = exportAllChecksumHex(payload) else {
            NSLog("PersistenceStore: ronde41_03 exportAll gagal normalisasi/checksum payload")
            return nil
        }
        let manifest = ExportAllManifest(
            format: exportAllFormat,
            schemaVersion: payload.settings.schemaVersion,
            chatCount: payload.chats.count,
            messageCount: payload.chats.reduce(0) { $0 + $1.messages.count },
            checksumAlgorithm: "SHA-256")
        let bundle = ExportAllBundle(settings: payload.settings,
                                     chats: payload.chats,
                                     exportedAt: payload.exportedAt,
                                     manifest: manifest,
                                     checksum: checksum)
        guard let data62 = try? encoder.encode(bundle),
              data62.count <= CappedFile.importBundleMaxBytes else {
            NSLog("PersistenceStore: RONDE62_CHAT_INGRESS_CAPS exportAll melebihi cap byte impor, ditolak")
            return nil
        }
        return data62
    }

    static func importAll(data: Data) -> (AppSettings, [Chat])? {
        if let v = declaredSchemaVersion(data: data), v > supportedSchemaVersion {
            NSLog("PersistenceStore: ronde31-import-all-schema-too-new-rejected schemaVersion=%d", v)
            return nil
        }
        guard let b = try? decodeState(ExportAllBundle.self, from: data) else { return nil }
        // RONDE62_CHAT_INGRESS_CAPS: sebelum checksum/sort.
        guard chatIngressValid62(b.chats) else {
            NSLog("PersistenceStore: RONDE62_CHAT_INGRESS_CAPS importAll melebihi cap hitungan, ditolak")
            return nil
        }
        // ronde41_04_import_all_legacy_no_checksum: bundle lama tanpa
        // manifest DAN tanpa checksum diterima apa adanya (data lama
        // Bayu tidak dikunci); tepat satu dari keduanya ada = bundle
        // terpotong/diedit, ditolak terang.
        if b.manifest == nil && b.checksum == nil {
            NSLog("PersistenceStore: ronde41_04 importAll legacy tanpa checksum diterima")
        } else {
            // ronde41_05_import_all_checksum_mismatch_rejected:
            // manifest+checksum wajib konsisten dengan payload;
            // mismatch apa pun = nil, data lokal pemanggil utuh.
            guard let manifest = b.manifest,
                  let stored = b.checksum,
                  let exportedAt = b.exportedAt,
                  stored.count == 64,
                  stored.allSatisfy({ $0.isHexDigit }),
                  manifest.format == exportAllFormat,
                  manifest.checksumAlgorithm == "SHA-256",
                  manifest.schemaVersion == b.settings.schemaVersion,
                  manifest.schemaVersion <= supportedSchemaVersion,
                  manifest.chatCount == b.chats.count,
                  manifest.messageCount == b.chats.reduce(0, { $0 + $1.messages.count }),
                  let computed = exportAllChecksumHex(ExportAllPayload(
                      settings: b.settings, chats: b.chats,
                      exportedAt: exportedAt)),
                  stored.lowercased() == computed else {
                NSLog("PersistenceStore: ronde41_05 importAll checksum/manifest mismatch, ditolak")
                return nil
            }
        }
        var byID: [UUID: Chat] = [:]
        for chat in b.chats {
            if let prev = byID[chat.id], prev.updatedAt >= chat.updatedAt { continue }
            byID[chat.id] = chat
        }
        return (b.settings, byID.values.sorted { $0.updatedAt > $1.updatedAt })
    }

    // MARK: - Poles Final v3 Persistence (Draft Ketikan per Chat & Browser Mises)

    /// RONDE39_DRAFT_CAP: cap per draft + jumlah, sama di baca/tulis.
    static let chatDraftMaxBytesPerDraft = 128 * 1024
    static let chatDraftMaxCount = 200

    // RONDE70_DRAFT_LRU: eviksi cap 200 dulu alfabet (kecuali
    // kunci terlindungi ronde58), jadi draft yang baru disentuh
    // bisa terbuang mengalahkan draft lama alfabet-awal.
    // Timestamp sentuh terakhir di file pendamping
    // chat_drafts_meta.json; chat_drafts.json TETAP format lama
    // [String:String] agar downgrade tetap membaca draft (meta
    // diabaikan versi lama) dan meta rusak/hilang hanya
    // mengembalikan eviksi alfabet, tidak menghilangkan draft.
    static let chatDraftMetaMaxBytes70 = 256 * 1024

    static func loadChatDrafts() -> [String: String] {
        loadChatDraftsWithMeta70().drafts
    }

    static func loadChatDraftsWithMeta70()
        -> (drafts: [String: String], updatedAt: [String: Double]) {
        let url = root.appendingPathComponent("chat_drafts.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let map = try? decodeState([String: String].self, from: data) else {
            return ([:], [:])
        }
        let meta70 = loadChatDraftMeta70()
        let drafts70 = sanitizedChatDrafts(map, updatedAt: meta70)
        return (drafts70, sanitizedDraftMeta70(meta70, keeping: drafts70))
    }

    private static func loadChatDraftMeta70() -> [String: Double] {
        let url = root.appendingPathComponent("chat_drafts_meta.json")
        guard let data = try? CappedFile.data(
                at: url, maxBytes: chatDraftMetaMaxBytes70),
              let map = try? decodeState([String: Double].self, from: data)
        else { return [:] }
        return map
    }

    /// Meta hanya untuk draft yang bertahan; nilai non-finite/
    /// negatif dibuang (= tertua), masa depan di-clamp ke now
    /// agar clock skew/restore tidak mengunci slot selamanya.
    nonisolated static func sanitizedDraftMeta70(
        _ meta: [String: Double],
        keeping drafts: [String: String],
        now: Double = Date().timeIntervalSince1970
    ) -> [String: Double] {
        var out: [String: Double] = [:]
        for (key, value) in meta where drafts[key] != nil {
            guard value.isFinite, value > 0 else { continue }
            out[key] = min(value, now)
        }
        return out
    }

    nonisolated static func sanitizedChatDrafts(
        _ drafts: [String: String],
        protectedKeys: [String] = ["__draft__"],
        updatedAt: [String: Double] = [:]
    ) -> [String: String] {
        // RONDE58_DRAFT_PROTECTED_KEYS: kunci terlindungi (aktif +
        // __draft__) didahulukan; kunci asing dari file restore
        // (bukan UUID/__draft__) dibuang. RONDE70_DRAFT_LRU:
        // sisanya terbaru-dulu menurut timestamp, seri/tanpa meta
        // (upgrade v1) jatuh ke alfabet = perilaku lama persis.
        var seen70 = Set<String>()
        let protected70 = protectedKeys.filter {
            seen70.insert($0).inserted
        }
        let rest70 = drafts.keys
            .filter { !seen70.contains($0) }
            .sorted { a, b in
                let ta70 = updatedAt[a] ?? 0
                let tb70 = updatedAt[b] ?? 0
                if ta70 != tb70 { return ta70 > tb70 }
                return a < b
            }
        var out: [String: String] = [:]
        for key in protected70 + rest70 {
            if out.count >= chatDraftMaxCount { break }
            guard key == "__draft__" || UUID(uuidString: key) != nil,
                  let value = drafts[key] else { continue }
            out[key] = capUTF8(value, maxBytes: chatDraftMaxBytesPerDraft)
        }
        return out
    }

    @discardableResult
    static func saveChatDrafts(_ drafts: [String: String],
                               protectedKeys: [String] = ["__draft__"],
                               updatedAt: [String: Double]? = nil) -> Bool {
        // updatedAt nil = pertahankan meta disk untuk kunci yang
        // bertahan (replay jurnal/rollback jalur lama); eksplisit
        // (termasuk [:]) = meta persis itu, terprune ke survivor.
        let clean70 = sanitizedChatDrafts(
            drafts, protectedKeys: protectedKeys,
            updatedAt: updatedAt ?? loadChatDraftMeta70())
        let url = root.appendingPathComponent("chat_drafts.json")
        guard let data = try? encoder.encode(clean70) else {
            NSLog("PersistenceStore: saveChatDrafts gagal encode")
            return false
        }
        guard writeProtectedAtomic(data, to: url) else { return false }
        // Meta sesudah draft: crash di antaranya = meta basi yang
        // diprune saat load. Gagal meta tidak menggagalkan draft
        // yang sudah tertulis (banner DRAFT_NOT_PERSISTED hanya
        // untuk draft), cukup dicatat.
        let meta70 = sanitizedDraftMeta70(
            updatedAt ?? loadChatDraftMeta70(), keeping: clean70)
        let metaURL70 = root.appendingPathComponent(
            "chat_drafts_meta.json")
        if let metaData70 = try? encoder.encode(meta70),
           !writeProtectedAtomic(metaData70, to: metaURL70,
                                 maxBytes: chatDraftMetaMaxBytes70) {
            NSLog("PersistenceStore: saveChatDrafts meta gagal tulis, draft tetap tersimpan")
        }
        return true
    }

    // RONDE58_TAB_SANITIZE: cap jumlah hanya di pintu buka tab;
    // load/restore dulu memulihkan semua record (file 32 MB =
    // ribuan controller) dan title/urlString bebas membuat save
    // requireAll gagal selamanya diam-diam. Sanitasi sama di
    // baca/tulis: maks 12 suffix (tab aktif di ekor), title cap
    // 1 KB, URL >256 KB di-skip (jangan dipotong: URL terpotong
    // menavigasi ke tempat salah).
    nonisolated static func sanitizedBrowserTabs(
        _ list: [BrowserTabSnapshotRecord]
    ) -> [BrowserTabSnapshotRecord] {
        // RONDE98_BROWSER_OPEN_CRASH_GATE: tab restore adalah
        // yang pertama dimuat saat browser dibuka. URL s.d.
        // 256 KB / skema data:/file:/javascript: dari snapshot
        // lama/korup tidak boleh auto-load (jetsam/FC berulang
        // tiap buka): degrade jadi tab segar about:blank.
        // ID duplikat diregenerasi: ForEach Identifiable dengan
        // ID sama adalah undefined behavior SwiftUI.
        var seenIDs98 = Set<UUID>()
        return list.suffix(12).compactMap { rec in
            // RONDE95_LEGACY_USERINFO_PURGE: batas disk tab;
            // snapshot lama ber-userinfo di-strip, tak bisa
            // dibersihkan dibuang (bukan ditulis ulang mentah).
            guard !rec.urlString.isEmpty,
                  let clean95 = BrowserSessionStore
                    .cleanedURLString95(rec.urlString)
            else { return nil }
            var r = rec
            if !seenIDs98.insert(r.id).inserted {
                r.id = UUID()
                seenIDs98.insert(r.id)
            }
            let scheme98 = URL(string: clean95)?.scheme?
                .lowercased() ?? ""
            let loadable98 = clean95.utf8.count <= 8_192
                && (scheme98 == "http" || scheme98 == "https"
                    || clean95.lowercased() == "about:blank")
            if loadable98 {
                r.urlString = clean95
                r.title = capUTF8(
                    BrowserSessionStore.cleanedURLString95(rec.title)
                        ?? clean95, maxBytes: 1_024)
            } else {
                r.urlString = "about:blank"
                r.title = "Tab Baru"
            }
            return r
        }
    }

    static func loadBrowserTabs() -> [BrowserTabSnapshotRecord] {
        let url = root.appendingPathComponent("browser_tabs.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(BrowserTabSnapshotRecord.self, from: data, sourceURL: url) else { return [] }
        let clean95 = sanitizedBrowserTabs(list)
        // RONDE95_LEGACY_USERINFO_PURGE: tulis ulang proaktif
        // agar kredensial lama tidak tinggal di disk menunggu
        // save berikutnya; saat restore-fenced tulis ditolak
        // gate (false) dan hanya memori yang bersih.
        if clean95 != list { _ = saveBrowserTabs(clean95) }
        return clean95
    }

    @discardableResult
    static func saveBrowserTabs(_ list: [BrowserTabSnapshotRecord]) -> Bool {
        let url = root.appendingPathComponent("browser_tabs.json")
        guard let data = encodeCappedArray(sanitizedBrowserTabs(list), label: "browser_tabs", requireAll: true) else { // RONDE57_TABS_REQUIRE_ALL
            NSLog("PersistenceStore: saveBrowserTabs gagal encode")
            return false
        }
        return writeProtectedAtomic(data, to: url)
    }

    /// RONDE60_HISTORY_CAPS: title cap 512 byte, URL >8 KB di-skip
    /// (jangan dipotong: URL terpotong menavigasi ke tempat salah),
    /// maks 500. Situs jahat ber-title/URL raksasa tidak lagi
    /// menumbuhkan memori + encode-penuh tiap didFinish.
    nonisolated static func sanitizedBrowserHistory60(
        _ list: [BrowserHistoryItem]
    ) -> [BrowserHistoryItem] {
        var seenIDs98 = Set<UUID>() // RONDE98_BROWSER_OPEN_CRASH_GATE
        return Array(list.prefix(500)).compactMap { item in
            // RONDE95_LEGACY_USERINFO_PURGE: batas disk riwayat.
            guard !item.urlString.isEmpty,
                  item.urlString.utf8.count <= 8_192,
                  let clean95 = BrowserSessionStore
                    .cleanedURLString95(item.urlString)
            else { return nil }
            var c = item
            if !seenIDs98.insert(c.id).inserted {
                c.id = UUID()
                seenIDs98.insert(c.id)
            }
            c.urlString = clean95
            c.title = capUTF8(
                BrowserSessionStore.cleanedURLString95(item.title)
                    ?? clean95, maxBytes: 512)
            return c
        }
    }

    static func loadBrowserHistory() -> [BrowserHistoryItem] {
        let url = root.appendingPathComponent("browser_history.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(BrowserHistoryItem.self, from: data, sourceURL: url) else { return [] }
        let clean95 = sanitizedBrowserHistory60(list)
        if clean95 != list { _ = saveBrowserHistory(clean95) } // RONDE95_LEGACY_USERINFO_PURGE
        return clean95
    }

    @discardableResult
    static func saveBrowserHistory(_ list: [BrowserHistoryItem]) -> Bool {
        let url = root.appendingPathComponent("browser_history.json")
        guard let data = encodeCappedArray(sanitizedBrowserHistory60(list), label: "browser_history") else {
            NSLog("PersistenceStore: saveBrowserHistory gagal encode")
            return false
        }
        return writeProtectedAtomic(data, to: url)
    }

    /// RONDE95_LEGACY_USERINFO_PURGE: bookmark dulu tanpa
    /// sanitizer sama sekali; kini cap judul/URL + strip
    /// userinfo di batas disk, maks 500 entri.
    nonisolated static func sanitizedBrowserBookmarks95(
        _ list: [BrowserBookmarkItem]
    ) -> [BrowserBookmarkItem] {
        var seenIDs98 = Set<UUID>() // RONDE98_BROWSER_OPEN_CRASH_GATE
        return Array(list.prefix(500)).compactMap { item in
            guard !item.urlString.isEmpty,
                  item.urlString.utf8.count <= 8_192,
                  let clean95 = BrowserSessionStore
                    .cleanedURLString95(item.urlString)
            else { return nil }
            var c = item
            if !seenIDs98.insert(c.id).inserted {
                c.id = UUID()
                seenIDs98.insert(c.id)
            }
            c.urlString = clean95
            c.title = capUTF8(
                BrowserSessionStore.cleanedURLString95(item.title)
                    ?? clean95, maxBytes: 512)
            c.folder = capUTF8(item.folder, maxBytes: 128)
            return c
        }
    }

    static func loadBrowserBookmarks() -> [BrowserBookmarkItem] {
        let url = root.appendingPathComponent("browser_bookmarks.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(BrowserBookmarkItem.self, from: data, sourceURL: url) else {
            return BrowserBookmarkItem.defaultDAppsAndSites
        }
        let clean95 = sanitizedBrowserBookmarks95(list)
        if clean95 != list { _ = saveBrowserBookmarks(clean95) } // RONDE95_LEGACY_USERINFO_PURGE
        return clean95
    }

    @discardableResult
    static func saveBrowserBookmarks(_ list: [BrowserBookmarkItem]) -> Bool {
        let url = root.appendingPathComponent("browser_bookmarks.json")
        guard let data = encodeCappedArray(sanitizedBrowserBookmarks95(list), label: "browser_bookmarks", requireAll: true) else { // RONDE57_BOOKMARKS_REQUIRE_ALL: insert-0, prefix membuang tertua/default; rollback pemanggil sudah ada
            NSLog("PersistenceStore: saveBrowserBookmarks gagal encode")
            return false
        }
        return writeProtectedAtomic(data, to: url)
    }

    /// Ronde 25: builtin kanonik (hanya enabled dari disk), user script
    /// tersanitasi; restore eksternal memaksa user script nonaktif.
    static func loadBrowserUserscripts(externalRestore: Bool = false) -> [BrowserUserscript] {
        let url = root.appendingPathComponent("browser_userscripts.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: 8 * 1024 * 1024),
              let saved = decodeArrayDefensively(BrowserUserscript.self, from: data, sourceURL: url) else {
            return BrowserUserscript.builtInCatalog
        }
        return UserscriptSecurityPolicy.sanitizedScripts(saved,
                                                         externalRestore: externalRestore)
    }

    @discardableResult
    static func saveBrowserUserscripts(_ list: [BrowserUserscript]) -> Bool {
        let url = root.appendingPathComponent("browser_userscripts.json")
        // RONDE57_USERSCRIPTS_REQUIRE_ALL: 24x512KB sah = 12MB >
        // cap 8MB; prefix membuang user script tertua diam-diam
        // sementara install klaim sukses.
        guard let data = encodeCappedArray(list, label: "browser_userscripts",
                                           maxBytes: CappedFile.smallJSONMaxBytes,
                                           requireAll: true) else {
            NSLog("PersistenceStore: saveBrowserUserscripts gagal encode")
            return false
        }
        return writeProtectedAtomic(data, to: url, maxBytes: CappedFile.smallJSONMaxBytes)
    }

    static func loadBrowserGMStorage(validScriptIDs: Set<String>? = nil) -> [String: [String: String]] {
        let url = root.appendingPathComponent("browser_gm_storage.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: 2 * 1024 * 1024),
              let map = try? decodeState([String: [String: String]].self, from: data) else { return [:] }
        let valid = validScriptIDs ?? Set(loadBrowserUserscripts().map(\.id))
        return UserscriptSecurityPolicy.sanitizedGMStorage(map, validScriptIDs: valid)
    }

    /// RONDE39_SAVE_BOOL + cap GM: false = tidak tertulis (termasuk
    /// map >2MB); pemanggil wajib rollback/balas error, bukan ok:true.
    static let browserGMStorageMaxBytes = 2 * 1024 * 1024
    @discardableResult
    static func saveBrowserGMStorage(_ map: [String: [String: String]]) -> Bool {
        let url = root.appendingPathComponent("browser_gm_storage.json")
        // ronde31-gm-storage-save-within-2mb-read-cap
        guard let data = try? encoder.encode(map) else {
            NSLog("PersistenceStore: saveBrowserGMStorage gagal encode")
            return false
        }
        if data.count > browserGMStorageMaxBytes {
            NSLog("PersistenceStore: ronde31-gm-storage-save-rejected %d byte > cap baca 2MB", data.count)
            return false
        }
        return writeProtectedAtomic(data, to: url, maxBytes: browserGMStorageMaxBytes)
    }

    static func loadBrowserDesktopDomains() -> Set<String> {
        let url = root.appendingPathComponent("browser_desktop_domains.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let arr = try? decodeState([String].self, from: data) else { return [] }
        return Set(arr)
    }

    @discardableResult
    static func saveBrowserDesktopDomains(_ domains: Set<String>) -> Bool {
        let url = root.appendingPathComponent("browser_desktop_domains.json")
        // RONDE57_DESKTOP_DOMAINS_GUARD: >500 dulu dipotong alfabet
        // dan return true (host baru berawalan akhir hilang diam-
        // diam); sekarang gagal terang, pemanggil rollback.
        guard domains.count <= 500 else {
            NSLog("PersistenceStore: RONDE57_DESKTOP_DOMAINS_GUARD %d domain > 500, ditolak utuh", domains.count)
            return false
        }
        guard let data = try? encoder.encode(Array(domains.sorted())) else {
            NSLog("PersistenceStore: saveBrowserDesktopDomains gagal encode")
            return false
        }
        return writeProtectedAtomic(data, to: url)
    }

    // MARK: - Log Aktivitas Persisten (Halaman Aktivitas Ala Muse)

    // Ronde 17 (Carbon): rotasi activity_items — maks 500 item
    // terbaru (array newest-first: insert di indeks 0) DAN total
    // encode <=4MB; cap per-field dalam byte UTF-8 agar 500 item
    // hampir selalu muat sekali encode. activityLogs UI (cap 200)
    // array terpisah, tidak pernah jadi sumber simpan ini.
    static let activityMaxItems = 500
    static let activityMaxBytes = 4 * 1024 * 1024

    nonisolated static func capUTF8(_ s: String, maxBytes: Int) -> String {
        guard s.utf8.count > maxBytes else { return s }
        let marker = "\u{2026}[truncated]"
        let budget = max(0, maxBytes - marker.utf8.count)
        var out = ""
        var used = 0
        for scalar in s.unicodeScalars {
            let n = String(scalar).utf8.count
            if used + n > budget { break }
            out.unicodeScalars.append(scalar)
            used += n
        }
        return out + marker
    }

    nonisolated static func sanitizedActivityItem(_ item: AgentActivityItem) -> AgentActivityItem {
        var c = item
        c.title = capUTF8(c.title, maxBytes: 300)
        c.chatTitle = capUTF8(c.chatTitle, maxBytes: 200)
        c.modelName = capUTF8(c.modelName, maxBytes: 200)
        c.summary = capUTF8(c.summary, maxBytes: 1_024)
        c.detailText = capUTF8(c.detailText, maxBytes: 4_096)
        c.argumentsText = capUTF8(c.argumentsText, maxBytes: 4_096)
        return c
    }

    nonisolated static func loadActivityItems() -> [AgentActivityItem] {
        activityLock.lock(); defer { activityLock.unlock() } // ronde31-activity-rmw-serialized
        let url = root.appendingPathComponent("activity_items.json")
        // Cap baca stateJSONMaxBytes (32MB >= 16MB) = jalur penyelamat
        // file lama pra-ronde17 yang sudah >4MB: tetap termuat sekali,
        // dipangkas, lalu ditulis balik bersih di bawah.
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(AgentActivityItem.self, from: data, sourceURL: url) else { return [] }
        let capped = list.prefix(activityMaxItems).map(sanitizedActivityItem)
        if data.count > activityMaxBytes || list.count > activityMaxItems {
            saveActivityItems(capped)
        }
        return capped
    }

    /// Ronde 20: audit persisten dari jalur tanpa AppStore
    /// (RunWorkspaceShellIntent headless, onToolExecution nil).
    /// Baca-tambah-tulis activity_items.json dengan cap yang sama.
    nonisolated static func appendActivityItem(_ item: AgentActivityItem) {
        activityLock.lock(); defer { activityLock.unlock() } // ronde31-activity-append-serialized
        var items = loadActivityItems()
        items.insert(item, at: 0)
        saveActivityItems(items)
    }

    @discardableResult
    nonisolated static func saveActivityItems(_ items: [AgentActivityItem]) -> Bool {
        activityLock.lock(); defer { activityLock.unlock() }
        let url = root.appendingPathComponent("activity_items.json")
        var capped = items.prefix(activityMaxItems).map(sanitizedActivityItem)
        while true {
            guard let data = try? encoder.encode(capped) else { return false }
            if data.count <= activityMaxBytes || capped.count <= 50 {
                return writeProtectedAtomic(data, to: url, keepBackup: false)
            }
            // Pangkas tertua per batch 50, bukan encode ulang per item.
            capped = Array(capped.prefix(max(50, capped.count - 50)))
        }
    }
}

// MARK: - RONDE38_BUNDLE_JOURNAL (37B: crash-atomic bundle restore)
//
// Ronde37 rollback in-process tidak menolong crash/kill di tengah
// commit. Jurnal ini meniru pola Drive ronde35/36: snapshot lama +
// baru di Documents/.bays-bundle-journal (DI LUAR root bays yang
// terekspos Files + dimirror Drive), meta ber-hash, fase
// prepared -> files_committed -> done. Nilai Keychain TIDAK pernah
// masuk jurnal (keychainVault selalu nil, meta hanya vaultCount);
// settings/chat snapshot memang secret-bearing seperti data aslinya,
// jadi direktori 0700 + excludedFromBackup + proteksi file penuh,
// dan dihapus sesudah commit/rollback terverifikasi.
// Recovery launch (sebelum AppStore dibuat): prepared = replay lama
// (vault belum tersentuh karena vault paling akhir, konsisten
// penuh); files_committed = replay baru + banner vault mungkin
// parsial (crash tengah vault tidak bisa dihindari tanpa menjurnal
// secret). Meta/snapshot tak terverifikasi = jurnal DIPERTAHANKAN +
// banner blokir, tidak ditebak dan tidak dihapus.
extension PersistenceStore {
    struct BundleJournalSnapshot: Codable {
        var bundle: FullAppBackupBundle // keychainVault SELALU nil
        var activity: [AgentActivityItem]
        var checkpoint: AgentCheckpoint?
        // RONDE66_DRAFT_ROLLBACK: draft snapshot lama/baru agar
        // crash sesudah filter draft tetap bisa di-replay utuh.
        // Opsional: jurnal lama tanpa field ini tetap ter-decode
        // (nil = draft tidak disentuh replay, perilaku lama).
        var chatDrafts: [String: String]?
        // RONDE70_DRAFT_LRU: timestamp draft ikut snapshot agar
        // replay tidak mengembalikan eviksi alfabet. Opsional:
        // jurnal lama tanpa field tetap ter-decode (nil = meta
        // disk dipertahankan untuk survivor).
        var chatDraftUpdatedAt70: [String: Double]? = nil
    }

    private struct BundleJournalMeta: Codable {
        var phase: String
        var createdAt: Date
        var oldSHA256: String
        var oldBytes: Int
        var newSHA256: String
        var newBytes: Int
        var vaultCount: Int
        var hash: String
    }

    static var bundleJournalDir: URL {
        rootURLWithoutCreating.deletingLastPathComponent()
            .appendingPathComponent(".bays-bundle-journal", isDirectory: true)
    }
    private static var bundleJournalMetaURL: URL {
        bundleJournalDir.appendingPathComponent("journal.json")
    }
    /// Jurnal belum terselesaikan = restore bundle/Drive + backup
    /// mirror + flush dilarang jalan di atas keadaan campuran.
    static var bundleJournalPending: Bool {
        FileManager.default.fileExists(atPath: bundleJournalMetaURL.path)
    }

    private static func bundleJournalHash(_ meta: BundleJournalMeta) -> String {
        let raw = [meta.phase, meta.oldSHA256, meta.newSHA256,
                   String(meta.oldBytes), String(meta.newBytes),
                   String(meta.vaultCount)].joined(separator: "|")
        return SHA256.hash(data: Data(raw.utf8))
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func writeBundleJournalFile(_ data: Data, to url: URL) -> Bool {
        do {
            try data.write(to: url, options: [
                .atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch { return false }
        if let handle = try? FileHandle(forWritingTo: url) {
            try? handle.synchronize(); try? handle.close()
        }
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize
        return size == data.count
    }

    private static func readBundleJournalMeta() -> BundleJournalMeta? {
        guard let data = try? CappedFile.data(
                at: bundleJournalMetaURL, maxBytes: CappedFile.smallJSONMaxBytes),
              let meta = try? CappedJSON.decode(
                BundleJournalMeta.self, from: data, using: decoder,
                maxDepth: JSONDepthGuard.persistenceMaxDepth),
              meta.hash == bundleJournalHash(meta)
        else { return nil }
        return meta
    }

    /// Tulis jurnal fase prepared. Meta ditulis TERAKHIR: crash
    /// sebelum meta = commit belum mulai, direktori yatim dibersihkan
    /// recovery. Gagal di titik mana pun = false, pemanggil WAJIB
    /// abort restore sebelum mutasi apa pun (fail-closed).
    static func writeBundleJournal(old: BundleJournalSnapshot,
                                   new: BundleJournalSnapshot,
                                   vaultCount: Int) -> Bool {
        guard old.bundle.keychainVault == nil,
              new.bundle.keychainVault == nil,
              let oldData = try? encoder.encode(old),
              let newData = try? encoder.encode(new),
              oldData.count <= CappedFile.importBundleMaxBytes,
              newData.count <= CappedFile.importBundleMaxBytes,
              DiskGuard.hasFree(neededBytes: Int64(oldData.count + newData.count))
        else {
            NSLog("PersistenceStore: RONDE38_BUNDLE_JOURNAL snapshot ditolak (cap/disk/vault)")
            return false
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: bundleJournalDir,
                                   withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        } catch { return false }
        var dir = bundleJournalDir
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        guard writeBundleJournalFile(
                oldData, to: bundleJournalDir.appendingPathComponent("old.json")),
              writeBundleJournalFile(
                newData, to: bundleJournalDir.appendingPathComponent("new.json"))
        else { return false }
        var meta = BundleJournalMeta(
            phase: "prepared", createdAt: Date(),
            oldSHA256: SHA256.hash(data: oldData)
                .map { String(format: "%02x", $0) }.joined(),
            oldBytes: oldData.count,
            newSHA256: SHA256.hash(data: newData)
                .map { String(format: "%02x", $0) }.joined(),
            newBytes: newData.count,
            vaultCount: vaultCount, hash: "")
        meta.hash = bundleJournalHash(meta)
        guard let metaData = try? encoder.encode(meta) else { return false }
        return writeBundleJournalFile(metaData, to: bundleJournalMetaURL)
    }

    /// Transisi fase (files_committed/done); snapshot tidak ditulis ulang.
    @discardableResult
    static func updateBundleJournalPhase(_ phase: String) -> Bool {
        guard var meta = readBundleJournalMeta() else { return false }
        meta.phase = phase
        meta.hash = bundleJournalHash(meta)
        guard let data = try? encoder.encode(meta) else { return false }
        return writeBundleJournalFile(data, to: bundleJournalMetaURL)
    }

    @discardableResult
    static func clearBundleJournal() -> Bool {
        try? FileManager.default.removeItem(at: bundleJournalDir)
        return !FileManager.default.fileExists(atPath: bundleJournalDir.path)
    }

    /// Preflight domain baru: semua encode + cap per domain lolos
    /// SEBELUM commit, agar kegagalan cap jadi abort pra-commit,
    /// bukan rollback di tengah jalan.
    static func bundleDomainPreflight(settings: AppSettings, chats: [Chat],
                                      memories: [MemoryItem],
                                      evalLogs: [EvalLogEntry],
                                      proposals: [ImprovementProposal],
                                      outbox: [OutboxItem]) -> Bool {
        guard let settingsData = try? encoder.encode(settings),
              settingsData.count <= CappedFile.stateJSONMaxBytes
        else { return false }
        for chat in chats {
            guard let data = try? encoder.encode(chat),
                  data.count <= CappedFile.stateJSONMaxBytes
            else { return false }
        }
        return encodeArrayStrict(memories, label: "memories") != nil
            && encodeArrayStrict(evalLogs, label: "evalLogs") != nil
            && encodeArrayStrict(proposals, label: "proposals") != nil
            && encodeArrayStrict(outbox, label: "outbox") != nil
    }

    /// Replay snapshot ke disk (idempoten): hapus chat disk di luar
    /// snapshot, tulis semua domain snapshot. strict=true untuk
    /// snapshot baru (tanpa pangkas diam-diam); snapshot lama
    /// non-strict agar recovery selalu bisa selesai.
    @discardableResult
    static func replayBundleSnapshot(_ snap: BundleJournalSnapshot,
                                     strict: Bool) -> Bool {
        var ok = true
        let snapIDs = Set(snap.bundle.chats.map(\.id))
        for diskChat in loadChats() where !snapIDs.contains(diskChat.id) {
            if !deleteChat(id: diskChat.id) { ok = false }
        }
        for chat in snap.bundle.chats {
            if !saveChat(chat) { ok = false }
        }
        if !saveSettings(snap.bundle.settings) { ok = false }
        if !saveMemoriesV3(snap.bundle.memories, strict: strict) { ok = false }
        if !saveEvalLogs(snap.bundle.evalLogs, strict: strict) { ok = false }
        if !saveProposals(snap.bundle.proposals, strict: strict) { ok = false }
        if !saveOutbox(snap.bundle.outbox, strict: strict) { ok = false }
        if !saveActivityItems(snap.activity) { ok = false }
        if let drafts66 = snap.chatDrafts,
           !saveChatDrafts(drafts66,
                           updatedAt: snap.chatDraftUpdatedAt70) {
            ok = false
        }
        if let checkpoint = snap.checkpoint {
            if !CheckpointStore.save(checkpoint) { ok = false }
        } else if !CheckpointStore.clear() { ok = false }
        return ok
    }

    private static func loadBundleJournalSnapshot(
        _ name: String, sha256: String, bytes: Int) -> BundleJournalSnapshot? {
        let url = bundleJournalDir.appendingPathComponent(name)
        guard let data = try? CappedFile.data(
                at: url, maxBytes: CappedFile.importBundleMaxBytes),
              data.count == bytes,
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined()
                == sha256,
              let snap = try? CappedJSON.decode(
                BundleJournalSnapshot.self, from: data, using: decoder,
                maxDepth: JSONDepthGuard.persistenceMaxDepth),
              snap.bundle.keychainVault == nil
        else { return nil }
        return snap
    }

    /// Recovery launch; WAJIB dipanggil sebelum AppStore dibuat
    /// (sub-service memuat state di init mereka). Mengembalikan
    /// banner untuk user, nil bila tidak ada jurnal/bersih diam-diam.
    static func recoverBundleJournalOnLaunch() -> String? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: bundleJournalDir.path) else { return nil }
        guard bundleJournalPending else {
            // Crash sebelum meta tertulis = commit belum mulai.
            _ = clearBundleJournal()
            return nil
        }
        guard let meta = readBundleJournalMeta() else {
            return "RESTORE_BUNDLE_JOURNAL_UNVERIFIED_RONDE38: jurnal restore bundle tidak terverifikasi; data tidak diubah dan restore/backup ditahan. Jangan hapus folder jurnal; coba buka ulang aplikasi atau impor ulang cadangan."
        }
        switch meta.phase {
        case "done":
            _ = clearBundleJournal()
            return nil
        case "prepared":
            guard let old = loadBundleJournalSnapshot(
                    "old.json", sha256: meta.oldSHA256, bytes: meta.oldBytes)
            else {
                return "RESTORE_BUNDLE_JOURNAL_UNVERIFIED_RONDE38: snapshot lama jurnal restore tidak terverifikasi; jurnal dipertahankan, restore/backup ditahan."
            }
            guard replayBundleSnapshot(old, strict: false) else {
                return "RESTORE_BUNDLE_JOURNAL_REPLAY_FAILED_RONDE38: pemulihan data lama belum selesai (ruang/file); jurnal dipertahankan dan akan dicoba lagi saat aplikasi dibuka."
            }
            _ = clearBundleJournal()
            return "Restore bundle terputus dipulihkan: data lama utuh kembali (RONDE38_BUNDLE_JOURNAL)."
        case "files_committed":
            guard let new = loadBundleJournalSnapshot(
                    "new.json", sha256: meta.newSHA256, bytes: meta.newBytes)
            else {
                return "RESTORE_BUNDLE_JOURNAL_UNVERIFIED_RONDE38: snapshot baru jurnal restore tidak terverifikasi; jurnal dipertahankan, restore/backup ditahan."
            }
            guard replayBundleSnapshot(new, strict: true) else {
                return "RESTORE_BUNDLE_JOURNAL_REPLAY_FAILED_RONDE38: penyelesaian restore bundle belum tuntas (ruang/file); jurnal dipertahankan dan akan dicoba lagi saat aplikasi dibuka."
            }
            _ = clearBundleJournal()
            if meta.vaultCount > 0 {
                return "RESTORE_BUNDLE_VAULT_PENDING_RONDE38: file hasil restore lengkap, tetapi kunci Keychain mungkin belum lengkap karena aplikasi terputus; impor ulang file cadangan yang sama untuk melengkapinya."
            }
            return "Restore bundle terputus diselesaikan: data baru utuh (RONDE38_BUNDLE_JOURNAL)."
        default:
            return "RESTORE_BUNDLE_JOURNAL_UNVERIFIED_RONDE38: fase jurnal restore tidak dikenal; jurnal dipertahankan, restore/backup ditahan."
        }
    }
}
