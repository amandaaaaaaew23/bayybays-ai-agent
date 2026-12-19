import Foundation

/// Ronde 16: guard ruang bebas + cap absolut jalur tulis (anti disk
/// exhaustion). Sebelumnya cp direktori, redirect shell, unduhan
/// browser berpanjang tak diketahui, dan saveMediaImage bisa memenuhi
/// disk iPhone tanpa batas. Aturan Carbon: tulis besar hanya bila
/// ruang bebas >= neededBytes + cadangan 256 MB (cadangan menjaga
/// iOS/SQLite tetap bisa bernapas; volumeAvailableCapacityFor-
/// ImportantUsage bisa sedikit optimistis karena purgeable space).
/// Bila kapasitas tak terbaca (nil) cap absolut tetap berlaku dan
/// tulis tidak diblokir semata karena metrik hilang.
enum DiskGuard {
    static let reserveBytes: Int64 = 256 * 1024 * 1024
    static let downloadMaxBytes: Int64 = 256 * 1024 * 1024
    static let downloadUnknownMinFreeBytes: Int64 = 512 * 1024 * 1024
    static let copyMaxBytes: Int64 = 256 * 1024 * 1024
    static let copyMaxFiles = 2_000
    static let redirectMaxBytes = 8 * 1024 * 1024
    static let mediaMaxBytes = 16 * 1024 * 1024

    static func freeBytes() -> Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let vals = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]),
           let avail = vals.volumeAvailableCapacityForImportantUsage {
            return avail
        }
        if let vals = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey]),
           let avail = vals.volumeAvailableCapacity {
            return Int64(avail)
        }
        return nil
    }

    static func hasFree(neededBytes: Int64) -> Bool {
        guard neededBytes >= 0 else { return false }
        guard let free = freeBytes() else { return true }
        return free - reserveBytes >= neededBytes
    }

    static func requireFree(neededBytes: Int64) throws {
        guard hasFree(neededBytes: neededBytes) else {
            throw NSError(domain: "bays.disk", code: 507,
                          userInfo: [NSLocalizedDescriptionKey:
                            "DISK_GUARD: ruang bebas tidak cukup (butuh \(neededBytes / 1024 / 1024)MB + cadangan 256MB), tulis dibatalkan."])
        }
    }
}
