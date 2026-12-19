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
    private static let activityLock = NSRecursiveLock()
    static var root: URL {
        rootLock.lock(); defer { rootLock.unlock() }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("bays", isDirectory: true)
        let legacy = docs.appendingPathComponent("MandyAgent", isDirectory: true)
        let fm = FileManager.default
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: legacy.path) {
            try? fm.moveItem(at: legacy, to: dir)
        }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // Migrasi rekursif per-file SEKALI (flag): file yang sengaja
        // dihapus user di folder baru tidak dibangkitkan lagi.
        let flag = dir.appendingPathComponent(".ronde31-legacy-migrated")
        if fm.fileExists(atPath: legacy.path), !fm.fileExists(atPath: flag.path) {
            if let en = fm.enumerator(at: legacy, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) {
                for case let src as URL in en {
                    let rel = String(src.path.dropFirst(legacy.path.count + 1))
                    if rel.isEmpty || rel.hasPrefix("..") { continue }
                    let dst = dir.appendingPathComponent(rel)
                    let vals = try? src.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                    if vals?.isSymbolicLink == true { continue }
                    if vals?.isDirectory == true {
                        try? fm.createDirectory(at: dst, withIntermediateDirectories: true)
                    } else if !fm.fileExists(atPath: dst.path) {
                        try? fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try? fm.copyItem(at: src, to: dst)
                    }
                }
            }
            try? Data("ronde31-legacy-migration-done".utf8).write(to: flag, options: [.atomic])
        }
        return dir
    }
    static var chatsDir: URL {
        let dir = root.appendingPathComponent("chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Workspace sandbox untuk tool file agent.
    static var agentWorkspace: URL {
        let dir = root.appendingPathComponent("AgentWorkspace", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Direktori unduhan Browser Rasa Mises (terbuka langsung di app Files iOS).
    static var downloadsDir: URL {
        let dir = root.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    /// Direktori biner lampiran foto chat (<sha256>.jpg) terpisah dari JSON chat agar ringan & anti-OOM.
    static var chatMediaDir: URL {
        let dir = root.appendingPathComponent("Media", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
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
        // ronde31-lossy-quarantine-corrupt-timestamp
        let dir = sourceURL?.deletingLastPathComponent() ?? root
        let base = sourceURL?.lastPathComponent ?? label
        let hash8 = SHA256.hash(data: data).prefix(4).map { String(format: "%02x", $0) }.joined()
        if let existing = try? FileManager.default.contentsOfDirectory(atPath: dir.path),
           existing.contains(where: { $0.hasPrefix(base + ".corrupt-") && $0.hasSuffix(hash8) }) { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let dst = dir.appendingPathComponent("\(base).corrupt-\(stamp)-\(hash8)")
        try? data.write(to: dst, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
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
    @discardableResult
    nonisolated static func saveDataReporting(_ data: Data, to url: URL,
                                              keepBackup: Bool = false) -> Bool {
        // ronde31-save-over-read-cap-rejected: jangan tulis JSON state
        // yang melebihi cap baca sendiri (32MB); file lama utuh.
        if url.pathExtension.lowercased() == "json", data.count > CappedFile.stateJSONMaxBytes {
            NSLog("PersistenceStore: ronde31-save-over-read-cap-rejected %@ %d byte > cap %d",
                  url.lastPathComponent, data.count, CappedFile.stateJSONMaxBytes)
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
               (try? CappedJSON.parseObject(with: prevData,
                                            options: [.allowFragments])) != nil {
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
    nonisolated static func writeProtectedAtomic(_ data: Data, to url: URL, keepBackup: Bool = false) {
        saveDataReporting(data, to: url, keepBackup: keepBackup)
    }

    /// Encode array dengan pangkas terang (halving dari ekor) agar muat cap baca.
    nonisolated static func encodeCappedArray<T: Encodable>(_ items: [T], label: String, maxBytes: Int = CappedFile.stateJSONMaxBytes) -> Data? {
        // ronde31-save-array-trim-to-read-cap
        var kept = items
        while true {
            guard let data = try? encoder.encode(kept) else { return nil }
            if data.count <= maxBytes { return data }
            if kept.isEmpty { return nil }
            let newCount = kept.count / 2
            NSLog("PersistenceStore: ronde31-save-array-trim-to-read-cap %@ %d->%d item (%d byte)",
                  label, kept.count, newCount, data.count)
            kept = Array(kept.prefix(newCount))
        }
    }

    static func saveChatAttachmentImage(_ jpegData: Data) -> (fileName: String, width: Int, height: Int) {
        let hashHex = SHA256.hash(data: jpegData).map { String(format: "%02x", $0) }.joined()
        let fileName = "\(hashHex).jpg"
        let dest = chatMediaDir.appendingPathComponent(fileName)
        if !FileManager.default.fileExists(atPath: dest.path) {
            writeProtectedAtomic(jpegData, to: dest)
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
                    let saved = saveChatAttachmentImage(imgData)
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
        if FileManager.default.fileExists(atPath: url.path),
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

    static func saveSettings(_ settings: AppSettings) {
        let url = root.appendingPathComponent("settings.json")
        if let data = try? encoder.encode(settings) {
            if !saveDataReporting(data, to: url, keepBackup: true) {
                NSLog("PersistenceStore: ronde31-save-settings-rejected-or-failed (cap/gagal tulis), file lama utuh")
            }
        } else {
            NSLog("PersistenceStore: saveSettings gagal encode")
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
                    // Migrasi v2: bersihkan chat 0 pesan yang menumpuk di v1
                    try? fm.removeItem(at: f)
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

    static func saveChat(_ chat: Chat) {
        // Invarian v2: chat 0 pesan tidak pernah disimpan ke disk
        guard !chat.messages.isEmpty else {
            deleteChat(id: chat.id)
            return
        }
        let slimmed = externalizeChatImages(chat)
        let url = chatsDir.appendingPathComponent("\(slimmed.id.uuidString).json")
        if let data = try? encoder.encode(slimmed) {
            if !saveDataReporting(data, to: url) {
                NSLog("PersistenceStore: ronde31-save-chat-rejected-or-failed (cap/gagal tulis), file lama utuh")
            }
        } else {
            NSLog("PersistenceStore: saveChat gagal encode")
        }
    }

    static func deleteChat(id: UUID) {
        try? FileManager.default.removeItem(at: chatsDir.appendingPathComponent("\(id.uuidString).json"))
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
        return list
    }

    static func saveMCPAudit(_ entries: [MCPAuditEntry]) {
        let url = root.appendingPathComponent("mcp_audit.json")
        if let data = encodeCappedArray(entries, label: "mcp_audit") {
            writeProtectedAtomic(data, to: url)
        }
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
                if item.updatedAt > prev.updatedAt { byID[item.id] = item }
            } else { byID[item.id] = item; order.append(item.id) }
        }
        return order.compactMap { byID[$0] }
    }

    static func saveMemoriesV3(_ items: [MemoryItem]) {
        let url = root.appendingPathComponent("memories_v3.json")
        if let data = encodeCappedArray(items, label: "memories_v3") {
            if !saveDataReporting(data, to: url, keepBackup: true) {
                NSLog("PersistenceStore: saveMemoriesV3 gagal tertulis")
            }
        } else {
            NSLog("PersistenceStore: saveMemoriesV3 gagal encode")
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

    static func saveOutbox(_ items: [OutboxItem]) {
        let url = root.appendingPathComponent("outbox.json")
        if let data = encodeCappedArray(items, label: "outbox") {
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadEvalLogs() -> [EvalLogEntry] {
        let url = root.appendingPathComponent("eval_logs.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(EvalLogEntry.self, from: data, sourceURL: url) else { return [] }
        return list
    }

    static func saveEvalLogs(_ entries: [EvalLogEntry]) {
        let url = root.appendingPathComponent("eval_logs.json")
        if let data = encodeCappedArray(entries, label: "eval_logs") {
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadProposals() -> [ImprovementProposal] {
        let url = root.appendingPathComponent("eval_proposals.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(ImprovementProposal.self, from: data, sourceURL: url) else { return [] }
        return list
    }

    static func saveProposals(_ list: [ImprovementProposal]) {
        let url = root.appendingPathComponent("eval_proposals.json")
        if let data = encodeCappedArray(list, label: "eval_proposals") {
            writeProtectedAtomic(data, to: url)
        }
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
            return c.string ?? raw
        }
        for i in s.profiles.indices { s.profiles[i].baseURL = stripQuery(s.profiles[i].baseURL) }
        for i in s.freeModels.indices { s.freeModels[i].baseURL = stripQuery(s.freeModels[i].baseURL) }
        return s
    }

    static func exportFullBundle(_ bundle: FullAppBackupBundle) -> Data? {
        // ronde31-export-bundle-redact-unless-vault: PersistenceStore tidak
        // tahu enkripsi pemanggil; bundle bervault (jalur terenkripsi
        // bersecret) utuh, selain itu diredaksi agar export plaintext aman.
        var copy = bundle
        if copy.keychainVault == nil {
            copy.settings = redactedSettingsForExport(copy.settings)
        }
        return try? encoder.encode(copy)
    }

    /// Versi schema teratas bundle/settings bila terbaca dari JSON mentah.
    nonisolated static func declaredSchemaVersion(data: Data) -> Int? {
        guard let obj = (try? CappedJSON.parseObject(with: data)) as? [String: Any] else { return nil }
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
        if var full = try? decodeState(FullAppBackupBundle.self, from: data) {
            if full.schemaVersion > supportedSchemaVersion { return nil }
            var byID: [UUID: Chat] = [:]
            for chat in full.chats {
                if let prev = byID[chat.id], prev.updatedAt >= chat.updatedAt { continue }
                byID[chat.id] = chat
            }
            full.chats = byID.values.sorted { $0.updatedAt > $1.updatedAt }
            full.memories = dedupeMemories(full.memories)
            return full
        }
        // Fallback kompatibilitas file backup v1/v2 lama
        if let (legacySettings, legacyChats) = importAll(data: data) {
            let migratedMems = legacySettings.memories.map {
                MemoryItem(category: .fact, content: $0, sensitivity: .personal, sourceRef: "import-v1")
            }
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

    static func exportAll(settings: AppSettings, chats: [Chat]) -> Data? {
        // ronde31-export-all-redacted-plaintext
        struct Bundle: Codable { var settings: AppSettings; var chats: [Chat]; var exportedAt: Date }
        return try? encoder.encode(Bundle(settings: redactedSettingsForExport(settings),
                                          chats: chats, exportedAt: Date()))
    }

    static func importAll(data: Data) -> (AppSettings, [Chat])? {
        if let v = declaredSchemaVersion(data: data), v > supportedSchemaVersion {
            NSLog("PersistenceStore: ronde31-import-all-schema-too-new-rejected schemaVersion=%d", v)
            return nil
        }
        struct Bundle: Codable { var settings: AppSettings; var chats: [Chat]; var exportedAt: Date? }
        guard let b = try? decodeState(Bundle.self, from: data) else { return nil }
        var byID: [UUID: Chat] = [:]
        for chat in b.chats {
            if let prev = byID[chat.id], prev.updatedAt >= chat.updatedAt { continue }
            byID[chat.id] = chat
        }
        return (b.settings, byID.values.sorted { $0.updatedAt > $1.updatedAt })
    }

    // MARK: - Poles Final v3 Persistence (Draft Ketikan per Chat & Browser Mises)

    static func loadChatDrafts() -> [String: String] {
        let url = root.appendingPathComponent("chat_drafts.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let map = try? decodeState([String: String].self, from: data) else { return [:] }
        return map
    }

    static func saveChatDrafts(_ drafts: [String: String]) {
        let url = root.appendingPathComponent("chat_drafts.json")
        if let data = try? encoder.encode(drafts) {
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadBrowserTabs() -> [BrowserTabSnapshotRecord] {
        let url = root.appendingPathComponent("browser_tabs.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(BrowserTabSnapshotRecord.self, from: data, sourceURL: url) else { return [] }
        return list
    }

    static func saveBrowserTabs(_ list: [BrowserTabSnapshotRecord]) {
        let url = root.appendingPathComponent("browser_tabs.json")
        if let data = encodeCappedArray(list, label: "browser_tabs") {
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadBrowserHistory() -> [BrowserHistoryItem] {
        let url = root.appendingPathComponent("browser_history.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(BrowserHistoryItem.self, from: data, sourceURL: url) else { return [] }
        return list
    }

    static func saveBrowserHistory(_ list: [BrowserHistoryItem]) {
        let url = root.appendingPathComponent("browser_history.json")
        if let data = encodeCappedArray(Array(list.prefix(500)), label: "browser_history") {
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadBrowserBookmarks() -> [BrowserBookmarkItem] {
        let url = root.appendingPathComponent("browser_bookmarks.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let list = decodeArrayDefensively(BrowserBookmarkItem.self, from: data, sourceURL: url) else {
            return BrowserBookmarkItem.defaultDAppsAndSites
        }
        return list
    }

    static func saveBrowserBookmarks(_ list: [BrowserBookmarkItem]) {
        let url = root.appendingPathComponent("browser_bookmarks.json")
        if let data = encodeCappedArray(list, label: "browser_bookmarks") {
            writeProtectedAtomic(data, to: url)
        }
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

    static func saveBrowserUserscripts(_ list: [BrowserUserscript]) {
        let url = root.appendingPathComponent("browser_userscripts.json")
        if let data = encodeCappedArray(list, label: "browser_userscripts", maxBytes: 8 * 1024 * 1024) {
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadBrowserGMStorage(validScriptIDs: Set<String>? = nil) -> [String: [String: String]] {
        let url = root.appendingPathComponent("browser_gm_storage.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: 2 * 1024 * 1024),
              let map = try? decodeState([String: [String: String]].self, from: data) else { return [:] }
        let valid = validScriptIDs ?? Set(loadBrowserUserscripts().map(\.id))
        return UserscriptSecurityPolicy.sanitizedGMStorage(map, validScriptIDs: valid)
    }

    static func saveBrowserGMStorage(_ map: [String: [String: String]]) {
        let url = root.appendingPathComponent("browser_gm_storage.json")
        // ronde31-gm-storage-save-within-2mb-read-cap
        if let data = try? encoder.encode(map) {
            if data.count > 2 * 1024 * 1024 {
                NSLog("PersistenceStore: ronde31-gm-storage-save-rejected %d byte > cap baca 2MB", data.count)
                return
            }
            writeProtectedAtomic(data, to: url)
        }
    }

    static func loadBrowserDesktopDomains() -> Set<String> {
        let url = root.appendingPathComponent("browser_desktop_domains.json")
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let arr = try? decodeState([String].self, from: data) else { return [] }
        return Set(arr)
    }

    static func saveBrowserDesktopDomains(_ domains: Set<String>) {
        let url = root.appendingPathComponent("browser_desktop_domains.json")
        if let data = try? encoder.encode(Array(domains).sorted()) {
            writeProtectedAtomic(data, to: url)
        }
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

    nonisolated static func saveActivityItems(_ items: [AgentActivityItem]) {
        activityLock.lock(); defer { activityLock.unlock() }
        let url = root.appendingPathComponent("activity_items.json")
        var capped = items.prefix(activityMaxItems).map(sanitizedActivityItem)
        while true {
            guard let data = try? encoder.encode(capped) else { return }
            if data.count <= activityMaxBytes || capped.count <= 50 {
                writeProtectedAtomic(data, to: url, keepBackup: false)
                return
            }
            // Pangkas tertua per batch 50, bukan encode ulang per item.
            capped = Array(capped.prefix(max(50, capped.count - 50)))
        }
    }
}
