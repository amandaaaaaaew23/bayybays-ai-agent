import Foundation

/// Ronde 16: guard kedalaman nesting JSON input tak tepercaya
/// non-jaringan/non-file (WKScriptMessage.body, argumen tool LLM,
/// hasil JS bridge, input JSON manual Settings). Payload kecil bisa
/// sangat dalam ([[[...]]] 64 KB = 32.768 level) dan lolos semua cap
/// byte ronde 12/14; risiko nyata bukan parser Foundation (iOS 17
/// menolak ~512 level) melainkan traversal rekursif kode sendiri dan
/// NSException tak tertangkap dari data(withJSONObject:) pada pohon
/// berisi NaN/Infinity. Dua lapis iteratif, tanpa rekursi:
/// validateData = pre-scan byte O(n) O(1) stack sebelum parse;
/// validateObject = jalan pohon Any dengan stack eksplisit sebelum
/// isValidJSONObject/data(withJSONObject:).
enum JSONDepthGuard {
    static let toolArgsMaxBytes = 1 * 1024 * 1024
    static let toolArgsMaxDepth = 64
    static let scriptMessageMaxBytes = 1 * 1024 * 1024
    static let scriptMessageMaxDepth = 64
    static let scriptMessageMaxNodes = 50_000
    static let jsBridgeMaxBytes = 4 * 1024 * 1024
    static let jsBridgeMaxDepth = 64
    static let jsBridgeMaxNodes = 100_000
    static let settingsMaxBytes = 1 * 1024 * 1024
    static let settingsMaxDepth = 64
    static let internalRecursiveMaxDepth = 128
    static let networkMaxDepth = 64        // ronde17: jaringan/provider/MCP/file eksternal
    static let networkMaxBytes = 64 * 1024 * 1024  // selaras cap bundle backup terbesar
    static let persistenceMaxDepth = 128   // ronde17: file state milik sendiri

    /// Pre-scan byte: hitung kedalaman {/[ di luar string. State
    /// string/escape harus persis: \\" menutup string, \" tidak.
    /// Byte lanjutan UTF-8 multi-byte tidak pernah < 0x80, jadi aman
    /// dipindai per byte tanpa decode String.
    static func validateData(_ data: Data, maxBytes: Int, maxDepth: Int) -> Bool {
        guard data.count <= maxBytes else { return false }
        var depth = 0
        var inString = false
        var escaped = false
        for byte in data {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == 0x5C {          // backslash
                    escaped = true
                } else if byte == 0x22 {          // tanda kutip
                    inString = false
                }
                continue
            }
            switch byte {
            case 0x22:
                inString = true
            case 0x7B, 0x5B:                      // { [
                depth += 1
                if depth > maxDepth { return false }
            case 0x7D, 0x5D:                      // } ]
                depth -= 1
                if depth < 0 { return false }
            default:
                break
            }
        }
        return true
    }

    /// Validasi pohon Any (NSDictionary/NSArray dari WebKit) secara
    /// iteratif: kedalaman, jumlah node, total byte string, tipe
    /// hanya NSNull/String/NSNumber/NSArray/NSDictionary, dan
    /// NSNumber non-bool wajib finite (NaN/Infinity membuat
    /// data(withJSONObject:) melempar NSException = crash).
    static func validateObject(_ root: Any, maxDepth: Int, maxNodes: Int,
                               maxStringBytes: Int) -> Bool {
        var stack: [(value: Any, depth: Int)] = [(root, 1)]
        var nodes = 0
        var stringBytes = 0
        while let (value, depth) = stack.popLast() {
            nodes += 1
            if nodes > maxNodes { return false }
            if let dict = value as? [String: Any] {
                if depth > maxDepth { return false }
                for (key, child) in dict {
                    stringBytes += key.utf8.count
                    if stringBytes > maxStringBytes { return false }
                    stack.append((child, depth + 1))
                }
            } else if let arr = value as? [Any] {
                if depth > maxDepth { return false }
                for child in arr {
                    stack.append((child, depth + 1))
                }
            } else if let str = value as? String {
                stringBytes += str.utf8.count
                if stringBytes > maxStringBytes { return false }
            } else if value is NSNull {
                continue
            } else if let num = value as? NSNumber {
                if CFGetTypeID(num) != CFBooleanGetTypeID(), !num.doubleValue.isFinite {
                    return false
                }
            } else {
                return false
            }
        }
        return true
    }
}

/// Ronde 17: pintu parse JSON terpusat. Semua titik parse jaringan/
/// provider/MCP/file eksternal wajib lewat sini (pre-scan depth 64
/// sebelum parser Foundation); file state PersistenceStore memakai
/// maxDepth 128 lewat helper decodeState. Paritas dijaga grep
/// emulator: parse mentah Foundation hanya boleh ada di file ini.
enum CappedJSON {
    static func parseObject(with data: Data,
                            options: JSONSerialization.ReadingOptions = [],
                            maxDepth: Int = JSONDepthGuard.networkMaxDepth) throws -> Any {
        guard JSONDepthGuard.validateData(data, maxBytes: JSONDepthGuard.networkMaxBytes,
                                          maxDepth: maxDepth) else {
            throw NSError(domain: "CappedJSON", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "JSON_DEPTH_OR_SIZE_EXCEEDED"])
        }
        return try JSONSerialization.jsonObject(with: data, options: options)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data,
                                     maxDepth: Int = JSONDepthGuard.networkMaxDepth) throws -> T {
        try decode(type, from: data, using: JSONDecoder(), maxDepth: maxDepth)
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data,
                                     using decoder: JSONDecoder,
                                     maxDepth: Int = JSONDepthGuard.networkMaxDepth) throws -> T {
        guard JSONDepthGuard.validateData(data, maxBytes: JSONDepthGuard.networkMaxBytes,
                                          maxDepth: maxDepth) else {
            throw NSError(domain: "CappedJSON", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "JSON_DEPTH_OR_SIZE_EXCEEDED"])
        }
        return try decoder.decode(type, from: data)
    }
}
