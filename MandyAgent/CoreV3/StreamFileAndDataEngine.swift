import Foundation
import CryptoKit

// Streaming file/data: RAM datar (chunk 64KB) untuk CSV/TSV RFC4180,
// JSONL, hash SHA-256/MD5, agregasi+rekonsiliasi, intip skema terbatas.
// Tidak ada jalur yang memuat seluruh file ke memori.
// MARK: - StreamFileAndDataEngine (CoreV3)
enum StreamFileAndDataEngine {
    static let ronde31Marker = "ronde31-stream-pending-key-caps"
    static let chunkSize = 65_536
    static let maxPendingRecordBytes = 4_194_304 // ronde31 cap pending 4MB
    static let maxUniqueKeys = 10_000 // ronde31 cap kunci unik
    static let overflowBucket = "__overflow__"
    static let maxLineBytes = 1_048_576
    enum StreamError: Error, Equatable {
        case notAFile(String)
        case columnOutOfRange(Int)
        case recordTooLarge(Int) // ronde31-stream-pending-key-caps
        case tooManyKeys(Int)
    }

    // MARK: Pembaca baris streaming
    static func forEachLine(url: URL, _ body: (String) -> Void) throws {
        try forEachLineWhile(url: url) { line in body(line); return true }
    }
    static func forEachLineWhile(url: URL, _ body: (String) -> Bool) throws {
        let handle = try openForReading(url)
        defer { try? handle.close() }
        var buffer = Data()
        var offset = 0 // byte yang sudah dikonsumsi dari buffer
        var firstChunk = true
        var keepGoing = true
        func emit(_ data: Data) {
            var line = String(decoding: data, as: UTF8.self)
            if line.hasSuffix("\r") { line.removeLast() }
            keepGoing = body(line)
        }
        while keepGoing {
            let chunk = handle.readData(ofLength: chunkSize)
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if firstChunk {
                firstChunk = false
                if buffer.starts(with: [0xEF, 0xBB, 0xBF]) { offset = 3 }
            }
            while keepGoing {
                let view = buffer[offset...]
                if let newline = view.firstIndex(of: 0x0A) {
                    emit(Data(view[..<newline]))
                    offset = newline + 1
                } else if view.count > maxLineBytes {
                    emit(Data(view.prefix(maxLineBytes)))
                    offset += maxLineBytes
                } else {
                    break
                }
            }
            if offset > chunkSize {
                buffer.removeSubrange(..<offset)
                offset = 0
            }
        }
        if keepGoing && offset < buffer.count {
            emit(Data(buffer[offset...]))
        }
    }
    static func head(url: URL, lines: Int = 20, maxCharsPerLine: Int = 300) -> [String] {
        var out: [String] = []
        guard lines > 0 else { return out }
        try? forEachLineWhile(url: url) { line in
            out.append(String(line.prefix(maxCharsPerLine)))
            return out.count < lines
        }
        return out
    }
    static func tail(url: URL, lines: Int = 20, maxCharsPerLine: Int = 300) -> [String] {
        guard lines > 0 else { return [] }
        var ring: [String] = []
        try? forEachLine(url: url) { line in
            ring.append(String(line.prefix(maxCharsPerLine)))
            if ring.count > lines { ring.removeFirst() }
        }
        return ring
    }
    static func countLines(url: URL) throws -> (lines: Int, bytes: Int64) {
        let bytes = try fileSize(url)
        var lines = 0
        try forEachLine(url: url) { _ in lines += 1 }
        return (lines, bytes)
    }
    static func fileSize(_ url: URL) throws -> Int64 {
        let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else {
            throw StreamError.notAFile(url.lastPathComponent)
        }
        return Int64(values.fileSize ?? 0)
    }
    private static func openForReading(_ url: URL) throws -> FileHandle {
        _ = try fileSize(url)
        return try FileHandle(forReadingFrom: url)
    }

    // MARK: CSV / TSV
    static func parseCSVLine(_ line: String, delimiter: Character = ",") -> [String] {
        var fields: [String] = []
        var field = ""
        var inQuotes = false
        var iterator = line.makeIterator()
        var pending: Character?
        func nextChar() -> Character? {
            if let p = pending { pending = nil; return p }
            return iterator.next()
        }
        while let ch = nextChar() {
            if inQuotes {
                if ch == "\"" {
                    let following = iterator.next()
                    if following == "\"" {
                        field.append("\"")
                    } else {
                        inQuotes = false
                        pending = following
                    }
                } else {
                    field.append(ch)
                }
            } else if ch == "\"" && field.isEmpty {
                inQuotes = true
            } else if ch == delimiter {
                fields.append(field)
                field = ""
            } else {
                field.append(ch)
            }
        }
        fields.append(field)
        return fields
    }
    static func detectDelimiter(header: String) -> Character {
        let candidates: [Character] = [",", ";", "\t", "|"]
        var best: Character = ","
        var bestCount = 1
        for candidate in candidates {
            let count = parseCSVLine(header, delimiter: candidate).count
            if count > bestCount {
                bestCount = count
                best = candidate
            }
        }
        return best
    }
    static func forEachCSVRecord(url: URL, delimiter: Character? = nil, hasHeader: Bool = true, _ body: ([String]) -> Bool) throws {
        var resolved = delimiter
        var pendingRecord = ""
        var first = true
        var keepGoing = true
        var pendingError: StreamError?
        try forEachLineWhile(url: url) { line in
            // ronde31: pendingRecord tak boleh tumbuh tanpa cap (quote
            // tak tertutup); lewati 4MB = error terang, berhenti.
            if pendingRecord.utf8.count + line.utf8.count > maxPendingRecordBytes {
                pendingError = .recordTooLarge(pendingRecord.utf8.count + line.utf8.count)
                return false
            }
            if resolved == nil { resolved = detectDelimiter(header: line) }
            pendingRecord = pendingRecord.isEmpty ? line
                : pendingRecord + "\n" + line
            guard pendingRecord.filter({ $0 == "\"" }).count % 2 == 0 else {
                return true
            }
            let record = parseCSVLine(pendingRecord, delimiter: resolved ?? ",")
            pendingRecord = ""
            if first && hasHeader {
                first = false
                return true
            }
            first = false
            keepGoing = body(record)
            return keepGoing
        }
        if let pendingError { throw pendingError }
        if keepGoing && !pendingRecord.isEmpty && !(first && hasHeader) {
            _ = body(parseCSVLine(pendingRecord, delimiter: resolved ?? ","))
        }
    }
    static func csvHeader(url: URL, delimiter: Character? = nil) -> [String] {
        guard let first = head(url: url, lines: 1, maxCharsPerLine: 8192).first
        else { return [] }
        return parseCSVLine(first, delimiter: delimiter ?? detectDelimiter(header: first)).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: Agregasi
    struct Aggregate {
        var rows = 0
        var sums: [String: Double] = [:]
        var counts: [String: Int] = [:]
        var mins: [String: Double] = [:]
        var maxs: [String: Double] = [:]
        var malformed = 0
        var overflowRows = 0 // ronde31 baris masuk bucket overflow
        var total: Double { sums.values.reduce(0, +) }
        func mean(for category: String) -> Double? {
            guard let count = counts[category], count > 0, let sum = sums[category] else { return nil }
            return sum / Double(count)
        }
        var ranked: [(category: String, sum: Double, count: Int)] {
            sums.map { (category: $0.key, sum: $0.value, count: counts[$0.key] ?? 0) } .sorted { $0.sum > $1.sum }
        }
    }
    static func aggregateCSV(url: URL, categoryColumn: Int, valueColumn: Int, delimiter: Character? = nil) throws -> Aggregate {
        guard categoryColumn >= 0, valueColumn >= 0 else {
            throw StreamError.columnOutOfRange(min(categoryColumn, valueColumn))
        }
        var agg = Aggregate()
        try forEachCSVRecord(url: url, delimiter: delimiter) { cols in
            guard cols.count > max(categoryColumn, valueColumn) else {
                agg.malformed += 1
                return true
            }
            var category = cols[categoryColumn].trimmingCharacters(in: .whitespaces)
            // ronde31: kunci unik maks 10.000, sisanya bucket overflow.
            if agg.sums[category] == nil && agg.sums.count >= maxUniqueKeys && category != overflowBucket {
                category = overflowBucket; agg.overflowRows += 1
            }
            guard let value = parseNumber(cols[valueColumn]), value.isFinite else {
                agg.malformed += 1
                return true
            }
            agg.rows += 1
            agg.sums[category, default: 0] += value
            agg.counts[category, default: 0] += 1
            agg.mins[category] = min(agg.mins[category] ?? value, value)
            agg.maxs[category] = max(agg.maxs[category] ?? value, value)
            return true
        }
        return agg
    }

    /// Angka CSV: titik desimal, atau koma desimal Indonesia bila
    /// tidak ada titik ("1,5" -> 1.5; "1,000.50" tetap invalid).
    static func parseNumber(_ raw: String) -> Double? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.contains(".") { return Double(trimmed) }
        return Double(trimmed.replacingOccurrences(of: ",", with: "."))
    }
    static func aggregateCSV(url: URL, categoryName: String, valueName: String) throws -> Aggregate? {
        let header = csvHeader(url: url)
        guard let category = header.firstIndex(of: categoryName), let value = header.firstIndex(of: valueName) else { return nil }
        return try aggregateCSV(url: url, categoryColumn: category, valueColumn: value)
    }
    static func reconciles(_ agg: Aggregate) -> Bool {
        agg.counts.values.reduce(0, +) == agg.rows
            && agg.sums.keys.allSatisfy { agg.counts[$0] != nil }
            && !agg.sums.values.contains { $0.isNaN || $0.isInfinite }
    }
    static func reconciliationLine(_ agg: Aggregate) -> String {
        let counted = agg.counts.values.reduce(0, +)
        let status = reconciles(agg) ? "rekonsiliasi OK" : "REKONSILIASI GAGAL"
        return "\(status): \(agg.rows) baris, \(counted) terhitung, "
            + "\(agg.counts.count) kategori, \(agg.malformed) rusak, "
            + "total \(String(format: "%.2f", agg.total))"
    }

    // MARK: JSONL
    struct JSONLProfile {
        var rows = 0
        var malformed = 0
        var keyCounts: [String: Int] = [:]
        var overflowKeys = 0 // ronde31 kunci di luar cap 10.000
        var typeCounts: [String: Int] = [:]
        var keys: [String] { keyCounts.keys.sorted() }
    }
    static func profileJSONL(url: URL) throws -> JSONLProfile {
        var profile = JSONLProfile()
        try forEachLine(url: url) { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return }
            guard let data = trimmed.data(using: .utf8), let object = try? CappedJSON.parseObject(with: data),
                  let dict = object as? [String: Any] else {
                profile.malformed += 1
                return
            }
            profile.rows += 1
            for (key, value) in dict {
                var bucket = key
                if profile.keyCounts[bucket] == nil && profile.keyCounts.count >= maxUniqueKeys && bucket != overflowBucket {
                    bucket = overflowBucket; profile.overflowKeys += 1
                }
                profile.keyCounts[bucket, default: 0] += 1
                profile.typeCounts[jsonTypeName(value), default: 0] += 1
            }
        }
        return profile
    }
    static func forEachJSONLObject(url: URL, _ body: ([String: Any]) -> Bool) throws {
        try forEachLineWhile(url: url) { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8), let object = try? CappedJSON.parseObject(with: data),
                  let dict = object as? [String: Any] else { return true }
            return body(dict)
        }
    }
    private static func jsonTypeName(_ value: Any) -> String {
        switch value {
        case is NSNull: return "null"
        case is String: return "string"
        case is [String: Any]: return "object"
        case is [Any]: return "array"
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? "bool" : "number"
        default: return "other"
        }
    }

    // MARK: Hash streaming
    static func sha256(url: URL) throws -> String {
        let handle = try openForReading(url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 262_144)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }
    static func md5(url: URL) throws -> String {
        let handle = try openForReading(url)
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while true {
            let chunk = handle.readData(ofLength: 262_144)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hex(hasher.finalize())
    }
    static func sha256(data: Data) -> String {
        hex(SHA256.hash(data: data))
    }
    static func fingerprint(url: URL) throws -> String {
        "\(try fileSize(url)):\(try sha256(url: url))"
    }
    static func filesIdentical(_ a: URL, _ b: URL) -> Bool {
        guard let sizeA = try? fileSize(a), let sizeB = try? fileSize(b), sizeA == sizeB, let hashA = try? sha256(url: a),
              let hashB = try? sha256(url: b) else { return false }
        return hashA == hashB
    }
    private static func hex<D: Sequence>(_ digest: D) -> String
    where D.Element == UInt8 {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Intip skema (payload prompt terbatas)
    static func schemaPeek(url: URL) -> String {
        head(url: url, lines: 6).joined(separator: "\n")
    }
    static func schemaSummary(url: URL) -> String {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "csv", "tsv": let header = csvHeader(url: url, delimiter: ext == "tsv" ? "\t" : nil)
            let sample = head(url: url, lines: 3)
            return "kolom (\(header.count)): \(header.joined(separator: ", "))\n"
                + sample.joined(separator: "\n")
        case "jsonl", "ndjson": guard let profile = try? profileJSONL(url: url) else {
                return schemaPeek(url: url)
            }
            let types = profile.typeCounts.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: ", ")
            return "JSONL \(profile.rows) baris, \(profile.malformed) rusak\n"
                + "kunci: \(profile.keys.joined(separator: ", "))\ntipe: \(types)"
        default: return schemaPeek(url: url)
        }
    }
}
