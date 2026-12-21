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

/// Ronde 15: enumerasi direktori ber-cap jumlah item.
///
/// Sebelumnya ls/tree/find/file_list/JS fs.list memuat seluruh isi
/// direktori (contentsOfDirectory) dan output-nya tanpa batas: folder
/// hasil restore/unduhan berisi puluhan ribu file bisa memaksa alokasi
/// array URL + string output raksasa. shallowList memakai enumerator
/// .skipsSubdirectoryDescendants (hanya anak langsung) dan berhenti
/// tepat sesudah item ke-(maxItems+1) terlihat (flag truncated), jadi
/// direktori sebesar apa pun tidak pernah dimuat utuh.
enum CappedEnumeration {
    static let shellListMaxItems = 1000     // ls / file_list
    static let jsListMaxItems = 2000        // JS fs.list
    static let treeMaxEntriesPerDir = 100
    static let treeMaxLines = 500
    static let findMaxScanned = 10000       // entri dikunjungi find
    static let findMaxResults = 1000        // hasil find ditampilkan
    static let grepMaxFilesScanned = 5000   // file dipindai grep rekursif
    static let grepMaxHits = 1000           // baris hit grep
    static let backupMaxFiles = 20000       // file lokal backup Drive

    /// Anak langsung `dir`, maks `maxItems`; truncated=true bila ada lebih.
    static func shallowList(at dir: URL, maxItems: Int) throws
        -> (items: [URL], truncated: Bool) {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir),
              isDir.boolValue else {
            throw NSError(domain: "bays.file", code: 404,
                          userInfo: [NSLocalizedDescriptionKey:
                              "ENUM_NOT_DIRECTORY: bukan direktori."])
        }
        guard let en = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsSubdirectoryDescendants]) else {
            return ([], false)
        }
        var items: [URL] = []
        items.reserveCapacity(min(maxItems, 256))
        var truncated = false
        while let url = en.nextObject() as? URL {
            // autoreleasepool per iterasi: enumerator ObjC menumpuk
            // objek temporer pada direktori besar.
            let keep: Bool = autoreleasepool {
                if items.count >= maxItems { return false }
                items.append(url)
                return true
            }
            if !keep { truncated = true; break }
        }
        return (items, truncated)
    }
}

/// RONDE103_JSJSON_FC_FIX: JSONSerialization.data(withJSONObject:)
/// melempar NSException ObjC (SIGABRT, tidak tertangkap try?)
/// untuk objek tidak valid: fragment top-level String/Number/
/// Bool, NaN/Infinity, kunci bukan String, tipe non-JSON
/// (Date/URL/Data/custom). Crash device 21 Des 2026 persis ini:
/// jsJSON(script.id) String top-level di buildWrappedUserscript
/// saat browser dibuka. Semua situs app WAJIB lewat sini:
/// sanitasi rekursif ke tipe JSON murni, fragment dibungkus
/// array lalu dibuka, validasi isValidJSONObject SEBELUM data.
enum SafeJSON103 {
    static func sanitize(_ value: Any, depth: Int = 0) -> Any {
        if depth > 64 { return NSNull() }
        // Bool vs NSNumber dibedakan via CFBoolean: cast
        // NSNumber(1) ke Bool ikut sukses lewat bridging dan
        // akan mengubah angka 1 jadi true.
        if CFGetTypeID(value as CFTypeRef)
            == CFBooleanGetTypeID(),
           let b = value as? Bool {
            return b
        }
        switch value {
        case let s as String:
            return s
        case let n as NSNumber:
            // NaN/Infinity tidak valid JSON -> null.
            return n.doubleValue.isFinite ? n : NSNull()
        case is NSNull:
            return NSNull()
        case let arr as [Any]:
            return arr.prefix(100_000).map {
                sanitize($0, depth: depth + 1)
            }
        case let dict as [String: Any]:
            var out: [String: Any] = [:]
            for (k, v) in dict.prefix(100_000) {
                out[k] = sanitize(v, depth: depth + 1)
            }
            return out
        case let dict as NSDictionary:
            var out: [String: Any] = [:]
            for (k, v) in dict.prefix(100_000) {
                out[String(describing: k)] =
                    sanitize(v, depth: depth + 1)
            }
            return out
        case let arr as NSArray:
            return arr.prefix(100_000).map {
                sanitize($0, depth: depth + 1)
            }
        case let d as Date:
            return ISO8601DateFormatter().string(from: d)
        case let u as URL:
            return u.absoluteString
        case let data as Data:
            return data.base64EncodedString()
        default:
            // Tipe tak dikenal: string terbatas, bukan exception.
            return String(String(describing: value).prefix(4_096))
        }
    }

    static func data(withJSONObject value: Any,
                     options: JSONSerialization.WritingOptions = [])
        throws -> Data {
        let clean = sanitize(value)
        // Fragment top-level dibungkus array (satu-satunya
        // bentuk yang diterima dataWithJSONObject selain dict).
        let wrapped: [Any] = [clean]
        guard JSONSerialization.isValidJSONObject(wrapped) else {
            throw NSError(domain: "bays.safejson103", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    "SAFEJSON103_INVALID_OBJECT"])
        }
        let data = try JSONSerialization.data(
            withJSONObject: wrapped, options: options)
        // Buka bungkus hanya bila aslinya fragment; dict/array
        // asli dikembalikan apa adanya dari serialisasi langsung
        // yang sudah tervalidasi.
        if clean is [String: Any] || clean is [Any] {
            guard JSONSerialization.isValidJSONObject(clean)
            else {
                throw NSError(domain: "bays.safejson103", code: 2,
                    userInfo: [NSLocalizedDescriptionKey:
                        "SAFEJSON103_INVALID_CONTAINER"])
            }
            return try JSONSerialization.data(
                withJSONObject: clean, options: options)
        }
        // Fragment: kupas [ ] terluar dari hasil bungkus.
        guard data.count >= 2 else { return Data("null".utf8) }
        return data.subdata(in: 1..<(data.count - 1))
    }
}

