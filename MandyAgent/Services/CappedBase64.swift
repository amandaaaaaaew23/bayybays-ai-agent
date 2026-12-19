import Foundation

/// Ronde 15: decode/encode base64 ber-cap byte (anti-OOM input raksasa).
///
/// Sebelumnya 11 titik decode base64 langsung tanpa cap di titik decode;
/// sebagian terlindung cap jaringan/file di hulu (ronde 12/14), tetapi
/// JS b64dec dan shell base64 tidak. Helper ini menolak SEBELUM alokasi
/// decode: panjang input mentah (utf8.count, O(1)) dibandingkan dengan
/// rawInputMax = ((cap+2)/3)*4 + cap/24 + 64 (toleransi newline MIME
/// \r\n tiap 76 char + padding). Sesudah decode ukuran hasil dicek lagi.
///
/// Jalur cepat: input alfabet standar + padding rapi didecode langsung
/// tanpa salinan. Jalur normalisasi (MIME ber-newline, base64url -_,
/// tanpa padding) memvalidasi alfabet dulu — karakter asing = nil,
/// sama seperti perilaku lama — baru membuang whitespace, menerjemahkan
/// -_ ke +/, dan menambah padding. Pemeriksaan panjang selalu sebelum
/// normalisasi apa pun agar string raksasa tidak digandakan di RAM.
enum CappedBase64 {
    static let mediaMaxBytes = 32 * 1024 * 1024       // gambar lampiran chat
    static let pcMaxBytes = 16 * 1024 * 1024          // unduhan/screenshot/backup PC (selaras cap JSON PC)
    static let audioMaxBytes = 16 * 1024 * 1024       // audio TTS (selaras cap jaringan suara)
    static let ciphertextMaxBytes = 64 * 1024 * 1024  // ciphertext backup terenkripsi (selaras bundle impor)
    static let saltMaxBytes = 1024                    // salt PBKDF2
    static let textMaxBytes = 8 * 1024 * 1024         // JS b64dec / shell base64 (selaras cap teks)

    /// Panjang input mentah maksimum yang masih mungkin menghasilkan
    /// hasil <= maxDecodedBytes, termasuk newline MIME.
    static func rawInputMax(maxDecodedBytes: Int) -> Int {
        ((maxDecodedBytes + 2) / 3) * 4 + maxDecodedBytes / 24 + 64
    }

    static func decode(_ string: String, maxDecodedBytes: Int) -> Data? {
        guard maxDecodedBytes >= 0,
              string.utf8.count <= rawInputMax(maxDecodedBytes: maxDecodedBytes)
        else { return nil }
        // autoreleasepool: string input + Data hasil hidup bersamaan
        // (puncak ~2,33x cap); pool membebaskan temporer normalisasi.
        let data: Data? = autoreleasepool {
            if isCleanStandard(string) {
                return Data(base64Encoded: string)
            }
            guard let normalized = normalize(string) else { return nil }
            return Data(base64Encoded: normalized)
        }
        guard let data, data.count <= maxDecodedBytes else { return nil }
        return data
    }

    /// Encode ber-cap input (arah sebaliknya juga mengalokasi ~1,33x).
    static func encode(_ data: Data, maxInputBytes: Int) -> String? {
        guard data.count <= maxInputBytes else { return nil }
        return data.base64EncodedString()
    }

    private static func isCleanStandard(_ s: String) -> Bool {
        guard s.utf8.count % 4 == 0 else { return false }
        for scalar in s.unicodeScalars {
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", "+", "/", "=":
                continue
            default:
                return false
            }
        }
        return true
    }

    /// MIME/base64url/tanpa-padding -> standar ber-padding.
    /// Karakter di luar alfabet+whitespace = nil (invalid, bukan dibuang).
    private static func normalize(_ s: String) -> String? {
        var out = ""
        out.reserveCapacity(s.utf8.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "A"..."Z", "a"..."z", "0"..."9", "+", "/", "=":
                out.unicodeScalars.append(scalar)
            case "-":
                out.append("+")
            case "_":
                out.append("/")
            case " ", "\t", "\r", "\n":
                continue
            default:
                return nil
            }
        }
        let rem = out.utf8.count % 4
        if rem == 1 { return nil }  // panjang mustahil untuk base64
        if rem != 0 { out += String(repeating: "=", count: 4 - rem) }
        return out
    }
}
