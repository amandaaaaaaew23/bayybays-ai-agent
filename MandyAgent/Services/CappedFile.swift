import Foundation
import CryptoKit

/// Ronde 14: baca file lokal ber-cap byte (anti-OOM file raksasa).
///
/// Sebelumnya 40 titik memuat file utuh ke RAM lewat initializer
/// contentsOf Data dan 11 titik lewat contentsOf String, tanpa cek
/// ukuran dulu. File hasil restore/import/unduhan yang raksasa bisa
/// memaksa alokasi tak terbatas saat state dimuat, file diimpor,
/// atau shell/JS membaca workspace.
///
/// Helper ini: (1) stat dulu, file > cap ditolak sebelum byte dibaca;
/// (2) baca per chunk 64KB dan berhenti di cap+1, jadi file yang
/// tumbuh di antara stat dan baca (TOCTOU) tetap terikat cap.
/// Melebihi cap = throw `FILE_TOO_LARGE` (domain bays.file, 413);
/// pemanggil lama yang memakai try? berperilaku seperti file rusak.
enum CappedFile {
    // Cap per kelas jalur (byte). Longgar untuk pemakaian normal,
    // cukup kecil untuk mencegah OOM di iPhone.
    static let stateJSONMaxBytes = 32 * 1024 * 1024      // settings/chat/memori/browser state
    static let smallJSONMaxBytes = 8 * 1024 * 1024       // journal/checkpoint/history/draft
    static let mediaMaxBytes = 32 * 1024 * 1024          // gambar media chat
    static let snapshotMaxBytes = 16 * 1024 * 1024       // browser_snapshot.jpg
    static let importBundleMaxBytes = 64 * 1024 * 1024   // bundle backup utuh (selaras restore Drive)
    static let importSmallMaxBytes = 4 * 1024 * 1024     // tema/custom tool/katalog
    static let pcUploadMaxBytes = 8 * 1024 * 1024        // upload cepat PC (selaras uploadSmallFile)
    static let backupBinaryMaxBytes = 64 * 1024 * 1024   // biner backup Drive (selaras unduh restore)
    static let backupPlistMaxBytes = 8 * 1024 * 1024     // plist biner backup Drive
    static let textMaxBytes = 8 * 1024 * 1024            // teks workspace/shell/JS/impor markdown
    static let attachmentTextMaxBytes = 2 * 1024 * 1024  // lampiran teks composer
    static let scriptMaxBytes = 2 * 1024 * 1024          // userscript dari file

    static func tooLargeError(maxBytes: Int) -> NSError {
        NSError(domain: "bays.file", code: 413,
                userInfo: [NSLocalizedDescriptionKey:
                    "FILE_TOO_LARGE: file lokal melebihi cap \(maxBytes / 1024)KB, dibatalkan demi keamanan memori."])
    }

    /// Baca file utuh, throw bila ukurannya melebihi `maxBytes`.
    static func data(at url: URL, maxBytes: Int) throws -> Data {
        let cap = max(0, maxBytes)
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        if let isRegular = values?.isRegularFile, !isRegular {
            throw NSError(domain: "bays.file", code: 400,
                          userInfo: [NSLocalizedDescriptionKey: "FILE_NOT_REGULAR: bukan file reguler."])
        }
        if let size = values?.fileSize, size > cap {
            throw tooLargeError(maxBytes: cap)
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        data.reserveCapacity(min(cap, 256 * 1024))
        while data.count <= cap {
            let chunk = try handle.read(upToCount: min(64 * 1024, cap + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
        }
        guard data.count <= cap else { throw tooLargeError(maxBytes: cap) }
        return data
    }

    /// Baca file teks UTF-8 ber-cap; bukan UTF-8 valid = throw.
    static func text(at url: URL, maxBytes: Int) throws -> String {
        let data = try data(at: url, maxBytes: maxBytes)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "bays.file", code: 422,
                          userInfo: [NSLocalizedDescriptionKey: "FILE_NOT_UTF8: file bukan teks UTF-8 valid."])
        }
        return text
    }

    /// SHA-256 streaming per chunk: file sebesar apa pun, RAM terikat chunk.
    static func sha256Hex(at url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 64 * 1024), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
