import Foundation
import UIKit
import ImageIO

/// Ronde 16: decode gambar ber-cap dimensi (anti decompression bomb).
///
/// Sebelumnya 5 titik decode UIImage dari Data mendecode bitmap penuh sebelum
/// resize/tampil; file terkompresi kecil (mis. PNG 30000x30000) bisa
/// memaksa alokasi bitmap raksasa dan Jetsam OOM. Helper ini:
/// (1) cap byte input sebelum decode; (2) baca header lewat
/// CGImageSourceCopyPropertiesAtIndex dan tolak sisi >16.384 px atau
/// area >64 MP (Int64, anti overflow header jahat) SEBELUM decode;
/// header tanpa width/height = tolak fail-closed, tanpa fallback
/// decode penuh; (3) downsample langsung via
/// CGImageSourceCreateThumbnailAtIndex (FromImageAlways agar bukan
/// micro-thumbnail EXIF, WithTransform agar orientasi EXIF diterapkan
/// ke piksel, ShouldCacheImmediately agar rasterisasi selesai di
/// thread pemanggil bukan lazy di MainActor saat render SwiftUI).
/// Gambar multi-frame (GIF/WebP/HEIC) diambil frame 0 statis:
/// aman untuk lampiran/avatar/screenshot dan menahan animation bomb.
enum CappedImage {
    static let inputMaxBytes = 32 * 1024 * 1024   // cap byte masuk (selaras media)
    static let maxSidePixels = 16_384
    static let maxAreaPixels: Int64 = 64_000_000  // 64 MP ≈ 256 MB RGBA mentah
    static let chatMediaMaxPixel = 2_048          // loadMediaImage + snapshot browser
    static let attachmentMaxPixel = 1_568         // lampiran composer (selaras resize lama)
    static let pcScreenshotMaxPixel = 2_560       // screenshot PC 1440p tetap tajam
    static let wallpaperMaxPixel = 2_048
    static let avatarMaxPixel = 1_024

    static func decode(_ data: Data, maxPixelSize: Int,
                       maxInputBytes: Int = inputMaxBytes) -> UIImage? {
        guard !data.isEmpty, data.count <= maxInputBytes, maxPixelSize > 0 else { return nil }
        return autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
                  let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
                  width > 0, height > 0,
                  width <= Int64(maxSidePixels), height <= Int64(maxSidePixels),
                  width * height <= maxAreaPixels
            else { return nil }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0, thumbOptions as CFDictionary) else { return nil }
            // Transform EXIF sudah diterapkan ke piksel thumbnail;
            // orientation .up mencegah rotasi ganda.
            return UIImage(cgImage: cgThumb, scale: 1.0, orientation: .up)
        }
    }

    /// Ronde 17: varian decode langsung dari file (CGImageSourceCreateWithURL,
    /// ImageIO mmap/stream tanpa memuat Data utuh). Stat ukuran <=32MB,
    /// symlink ditolak, cek header 16.384px/64MP + thumbnail sama persis
    /// dengan decode(_:). autoreleasepool memastikan handle sumber (fd)
    /// tertutup sebelum kembali agar tidak menahan file saat cleanup Media.
    static func decodeFile(at url: URL, maxPixelSize: Int,
                           maxFileBytes: Int = inputMaxBytes) -> UIImage? {
        guard maxPixelSize > 0,
              let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isSymbolicLinkKey,
                                                               .isRegularFileKey]),
              values.isSymbolicLink != true,
              values.isRegularFile == true,
              let size = values.fileSize, size > 0, size <= maxFileBytes
        else { return nil }
        return autoreleasepool {
            let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
            guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary),
                  let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
                  let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
                  width > 0, height > 0,
                  width <= Int64(maxSidePixels), height <= Int64(maxSidePixels),
                  width * height <= maxAreaPixels
            else { return nil }
            let thumbOptions: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            ]
            guard let cgThumb = CGImageSourceCreateThumbnailAtIndex(
                source, 0, thumbOptions as CFDictionary) else { return nil }
            return UIImage(cgImage: cgThumb, scale: 1.0, orientation: .up)
        }
    }
}
