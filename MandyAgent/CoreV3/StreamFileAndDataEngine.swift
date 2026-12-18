import Foundation
import CryptoKit

// Streaming file/data: RAM datar untuk file besar, payload ke prompt dibatasi.

enum StreamFileAndDataEngine {
    /// Baca baris demi baris tanpa memuat seluruh file.
    static func forEachLine(url: URL, _ body: (String) -> Void) throws {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var buffer = Data()
        while true {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[..<nl]
                body(String(decoding: line, as: UTF8.self))
                buffer.removeSubrange(...nl)
            }
        }
        if !buffer.isEmpty { body(String(decoding: buffer, as: UTF8.self)) }
    }

    struct Aggregate { var rows = 0; var sums: [String: Double] = [:]
                       var counts: [String: Int] = [:] }

    /// Agregasi CSV streaming: kolom kategori + kolom angka.
    static func aggregateCSV(url: URL, categoryColumn: Int,
                             valueColumn: Int) throws -> Aggregate {
        var agg = Aggregate()
        var first = true
        try forEachLine(url: url) { line in
            if first { first = false; return }   // header
            let cols = line.split(separator: ",", omittingEmptySubsequences: false)
            guard cols.count > max(categoryColumn, valueColumn) else { return }
            let cat = String(cols[categoryColumn])
            let val = Double(cols[valueColumn]) ?? 0
            agg.rows += 1
            agg.sums[cat, default: 0] += val
            agg.counts[cat, default: 0] += 1
        }
        return agg
    }

    /// Rekonsiliasi: jumlah count kategori harus sama total baris.
    static func reconciles(_ agg: Aggregate) -> Bool {
        agg.counts.values.reduce(0, +) == agg.rows
            && !agg.sums.values.contains { $0.isNaN || $0.isInfinite }
    }

    static func sha256(url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 262_144)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Intip skema: header + 5 baris pertama, payload kecil untuk prompt.
    static func schemaPeek(url: URL) -> String {
        var lines: [String] = []
        try? forEachLine(url: url) { line in
            if lines.count < 6 { lines.append(String(line.prefix(300))) }
        }
        return lines.joined(separator: "\n")
    }
}
