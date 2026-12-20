import Foundation

/// Ronde 17 (Carbon): cleanup file Media/<sha256>.jpg yatim.
/// Chat/pesan terhapus meninggalkan file content-addressed selamanya;
/// sweep ini menghapus hanya yang terbukti yatim dan tua, fail-closed:
///
/// - Root set referensi dibangun dari DISK (bukan array memori):
///   semua chats/*.json + *.json.bak + settings.json + chat_drafts.json
///   dipindai mentah untuk pola <64hex>.jpg (pemindaian mentah menemukan
///   referensi walau JSON-nya korup; file yang ada tapi tak terbaca /
///   melewati cap = BATALKAN sweep, 0 hapus).
/// - Enumerasi Media/ >20.000 entri = batal (terpotong tidak aman).
/// - Target hanya file reguler non-symlink bernama persis
///   ^[0-9a-f]{64}\\.jpg$, tidak terujuk, umur max(creation, modification)
///   >7 hari (melindungi draft composer yang baru ditulis).
/// - Kuota maks 200 file / 100MB per jalan, tertua dulu.
/// - Throttle persisten maks 1x/24 jam; timestamp hanya ditulis
///   setelah sweep selesai tanpa abort.
enum MediaOrphanCleanup {
    static let graceSeconds: TimeInterval = 7 * 24 * 3_600
    static let throttleSeconds: TimeInterval = 24 * 3_600
    static let maxEnumerated = 20_000
    static let maxDeletedFiles = 200
    static let maxDeletedBytes: Int64 = 100 * 1024 * 1024

    struct Result {
        var deletedFiles = 0
        var deletedBytes: Int64 = 0
        var aborted = false
        var skippedThrottle = false
    }

    private static var stampURL: URL {
        PersistenceStore.root.appendingPathComponent("last_media_cleanup.txt")
    }

    static func runIfDue(now: Date = Date()) -> Result {
        // RONDE40_WORKSPACE_EPOCH: tangkap sebelum scan apa pun.
        let generation = PersistenceStore.currentRestoreGeneration
        // RONDE38_MEDIA_FENCE: sweep menilai referensi dari root lama;
        // jalan di tengah restore bisa menghapus media milik chat
        // hasil restore yang masih di staging. Abort = stamp tidak
        // ditulis, dicoba lagi sesudah restore.
        guard !PersistenceStore.isRestoreFenced else {
            return Result(aborted: true)
        }
        if let stampData = try? CappedFile.data(at: stampURL, maxBytes: 1024),
           let raw = String(data: stampData, encoding: .utf8),
           let last = TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           now.timeIntervalSince1970 - last < throttleSeconds {
            return Result(skippedThrottle: true)
        }
        let result = sweep(now: now, generation: generation)
        // Stamp hanya bila generasi tidak berubah selama sweep.
        if !result.aborted,
           generation == PersistenceStore.currentRestoreGeneration {
            PersistenceStore.saveDataReporting(
                Data(String(now.timeIntervalSince1970).utf8), to: stampURL)
        }
        return result
    }

    /// Kumpulkan nama file terujuk dari satu file JSON di disk.
    /// Mengembalikan nil bila file ada tetapi tidak terbaca/melewati cap
    /// (pemanggil wajib abort fail-closed); file tidak ada = set kosong.
    private static func referencedNames(in url: URL) -> Set<String>? {
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        guard let data = try? CappedFile.data(at: url, maxBytes: CappedFile.stateJSONMaxBytes),
              let text = String(data: data, encoding: .utf8) else { return nil }
        var names = Set<String>()
        let pattern = "[0-9a-fA-F]{64}\\.jpg"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            if let r = Range(match.range, in: text) {
                names.insert(String(text[r]).lowercased())
            }
        }
        return names
    }

    static func sweep(now: Date = Date(),
                      generation: Int = PersistenceStore.currentRestoreGeneration) -> Result {
        guard !PersistenceStore.isRestoreFenced else { // RONDE38_MEDIA_FENCE
            return Result(aborted: true)
        }
        let fm = FileManager.default
        var referenced = Set<String>()

        // Root set dari disk: chat + backup .bak + settings + draft.
        guard let chatFiles = try? fm.contentsOfDirectory(
            at: PersistenceStore.chatsDir, includingPropertiesForKeys: nil) else {
            return Result(aborted: true)
        }
        for file in chatFiles where file.lastPathComponent.hasSuffix(".json")
            || file.lastPathComponent.hasSuffix(".json.bak") {
            guard let names = referencedNames(in: file) else {
                return Result(aborted: true)
            }
            referenced.formUnion(names)
        }
        for extra in ["settings.json", "chat_drafts.json"] {
            guard let names = referencedNames(
                in: PersistenceStore.root.appendingPathComponent(extra)) else {
                return Result(aborted: true)
            }
            referenced.formUnion(names)
        }

        guard let entries = try? fm.contentsOfDirectory(
            at: PersistenceStore.chatMediaDir, includingPropertiesForKeys: nil) else {
            return Result(aborted: true)
        }
        guard entries.count <= maxEnumerated else {
            return Result(aborted: true)
        }

        let namePattern = "^[0-9a-f]{64}\\.jpg$"
        guard let nameRegex = try? NSRegularExpression(pattern: namePattern) else {
            return Result(aborted: true)
        }
        var candidates: [(url: URL, size: Int64, age: Date)] = []
        for entry in entries {
            let name = entry.lastPathComponent
            let range = NSRange(name.startIndex..., in: name)
            guard nameRegex.firstMatch(in: name, range: range) != nil,
                  !referenced.contains(name.lowercased()),
                  let values = try? entry.resourceValues(forKeys: [
                      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
                      .creationDateKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  values.isSymbolicLink != true
            else { continue }
            let newest = max(values.creationDate ?? .distantPast,
                             values.contentModificationDate ?? .distantPast)
            guard now.timeIntervalSince(newest) > graceSeconds else { continue }
            candidates.append((entry, Int64(values.fileSize ?? 0), newest))
        }
        candidates.sort { $0.age < $1.age }

        var result = Result()
        // RONDE40_WORKSPACE_EPOCH: kandidat dinilai dari root
        // generasi `generation`; verifikasi sebelum hapus pertama
        // dan tiap iterasi — restore yang selesai di tengah loop
        // tidak boleh membuat kandidat lama menghapus media baru.
        guard generation == PersistenceStore.currentRestoreGeneration else {
            return Result(aborted: true)
        }
        for candidate in candidates {
            if result.deletedFiles >= maxDeletedFiles
                || result.deletedBytes + candidate.size > maxDeletedBytes {
                break
            }
            // RONDE38_MEDIA_FENCE: hapus atomik terhadap begin fence;
            // fence mulai di tengah loop = berhenti, bukan lanjut.
            guard !PersistenceStore.isRestoreFenced,
                  generation == PersistenceStore.currentRestoreGeneration else {
                result.aborted = true
                break
            }
            if PersistenceStore.removeItemIfNotFenced(candidate.url) {
                result.deletedFiles += 1
                result.deletedBytes += candidate.size
            }
        }
        return result
    }
}
