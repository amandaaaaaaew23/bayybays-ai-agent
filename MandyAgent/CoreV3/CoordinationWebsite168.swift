import Foundation
import CryptoKit
import NaturalLanguage

// Ronde168 — Muse Coordination nyata + Website Builder +
// Local Model Manager/AI lokal (adapter native jujur).
//
// - Koordinasi: agent_plan action=execute menjalankan subtask
//   terstruktur sungguhan (subagent spesialis / tool langsung),
//   dependensi per gelombang, paralel hanya tool read-only,
//   kegagalan satu subtask tidak menjatuhkan run.
// - Website: tool website_build menulis proyek multi-file nyata
//   di workspace websites/<slug>/ + preview WKWebView + zip.
// - AI lokal: inferensi on-device nyata via NaturalLanguage
//   Apple (embedding/sentimen/ringkasan ekstraktif/keyword).
//   Model SLM GGUF diunduh terpisah (Qwen2.5-0.5B Apache-2.0);
//   runtime GGUF (llama.cpp) BELUM terintegrasi — status
//   BLOCKED jujur, tidak diklaim bisa chat offline.

// MARK: - Koordinasi: kontrak subtask

struct Subtask168: Equatable {
    var id: String
    var title: String
    var task: String
    var profile: String
    var dependsOn: [String]
    var toolName: String
    var toolArgsJSON: String

    var isDirectTool: Bool { !toolName.isEmpty }
    var isReadOnlyTool: Bool {
        Coordination168.readOnlyTools.contains(toolName)
    }
}

struct CoordinationError168: Error { let message: String }

enum Coordination168 {
    static let maxSubtasks = 5
    static let subtaskTimeoutSeconds: Double = 240
    static let readOnlyTools: Set<String> = [
        "calculator", "web_search", "web_fetch", "get_datetime",
        "file_list", "file_read", "device_info", "local_ai",
    ]

    /// Parse argumen agent_plan execute: subtasks terstruktur
    /// atau todos string (tiap todo = tugas subagent writer).
    static func parseSubtasks(args: [String: Any])
        -> Result<[Subtask168], CoordinationError168> {
        var out: [Subtask168] = []
        if let raw = args["subtasks"] as? [[String: Any]], !raw.isEmpty {
            for (i, dict) in raw.enumerated() {
                let task = (dict["task"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let tool = (dict["tool"] as? String ?? "")
                    .trimmingCharacters(in: .whitespaces)
                guard !task.isEmpty || !tool.isEmpty else {
                    return .failure(CoordinationError168(message: "subtask \(i + 1) kosong: isi task atau tool."))
                }
                var toolArgs = "{}"
                if let obj = dict["tool_args"] as? [String: Any],
                   let data = try? JSONSerialization.data(
                       withJSONObject: obj, options: [.sortedKeys]),
                   let s = String(data: data, encoding: .utf8) {
                    toolArgs = s
                } else if let s = dict["tool_args"] as? String, !s.isEmpty {
                    toolArgs = s
                }
                let deps = (dict["depends_on"] as? [String])
                    ?? (dict["depends_on"] as? [Any])?
                        .compactMap { "\($0)" } ?? []
                out.append(Subtask168(
                    id: (dict["id"] as? String).flatMap {
                        $0.isEmpty ? nil : $0 } ?? "s\(i + 1)",
                    title: (dict["title"] as? String).flatMap {
                        $0.isEmpty ? nil : $0 }
                        ?? String(task.prefix(60)),
                    task: task,
                    profile: (dict["profile"] as? String)
                        .flatMap { $0.isEmpty ? nil : $0 } ?? "writer",
                    dependsOn: deps,
                    toolName: tool,
                    toolArgsJSON: toolArgs))
            }
        } else if let todos = args["todos"] as? [String], !todos.isEmpty {
            out = todos.enumerated().map { i, t in
                Subtask168(id: "s\(i + 1)", title: String(t.prefix(60)),
                           task: t, profile: "writer",
                           dependsOn: [], toolName: "",
                           toolArgsJSON: "{}")
            }
        }
        guard !out.isEmpty else {
            return .failure(CoordinationError168(message: "subtasks/todos kosong untuk action=execute."))
        }
        guard out.count <= maxSubtasks else {
            return .failure(CoordinationError168(message: "maks \(maxSubtasks) subtask per koordinasi "
                + "(diberikan \(out.count))); pecah jadi dua panggilan."))
        }
        let ids = Set(out.map(\.id))
        guard ids.count == out.count else {
            return .failure(CoordinationError168(message: "id subtask duplikat."))
        }
        for s in out {
            for dep in s.dependsOn where !ids.contains(dep) || dep == s.id {
                return .failure(CoordinationError168(message: "depends_on tidak valid: \(s.id) -> \(dep)."))
            }
        }
        if waves(out) == nil {
            return .failure(CoordinationError168(message: "dependensi subtask membentuk siklus."))
        }
        return .success(out)
    }

    /// Gelombang topologis; nil bila siklus.
    static func waves(_ subtasks: [Subtask168]) -> [[Subtask168]]? {
        var done = Set<String>()
        var remaining = subtasks
        var result: [[Subtask168]] = []
        while !remaining.isEmpty {
            let wave = remaining.filter {
                $0.dependsOn.allSatisfy { done.contains($0) }
            }
            guard !wave.isEmpty else { return nil }
            result.append(wave)
            done.formUnion(wave.map(\.id))
            remaining.removeAll { done.contains($0.id) }
        }
        return result
    }

    /// Paralel hanya bila semua subtask gelombang = tool
    /// read-only independen; selain itu sekuensial.
    static func waveIsParallelSafe(_ wave: [Subtask168]) -> Bool {
        wave.count > 1 && wave.allSatisfy { $0.isReadOnlyTool }
    }
}

// MARK: - Website builder

enum WebsiteBuilder168 {
    static let maxFiles = 20
    static let maxFileBytes = 512 * 1024
    static let maxTotalBytes = 2 * 1024 * 1024
    static let allowedExtensions: Set<String> = [
        "html", "css", "js", "json", "svg", "txt", "md",
    ]

    static func slugify(_ raw: String) -> String {
        let lowered = raw.lowercased()
        var slug = ""
        for ch in lowered {
            if ch.isLetter || ch.isNumber {
                slug.append(ch)
            } else if !slug.isEmpty, !slug.hasSuffix("-") {
                slug.append("-")
            }
        }
        slug = String(slug.trimmingCharacters(
            in: CharacterSet(charactersIn: "-")).prefix(48))
        return slug.isEmpty ? "website" : slug
    }

    /// Nama file proyek aman: relatif, tanpa traversal/absolut,
    /// ekstensi whitelist, maks 3 level folder.
    static func isSafeProjectFile(_ path: String) -> Bool {
        let p = path.trimmingCharacters(in: .whitespaces)
        guard !p.isEmpty, !p.hasPrefix("/"), !p.contains("\\"),
              !p.contains("\0") else { return false }
        let parts = p.split(separator: "/").map(String.init)
        guard parts.count >= 1, parts.count <= 3 else { return false }
        for part in parts {
            guard part != ".", part != "..", !part.hasPrefix("."),
                  part.allSatisfy({
                      $0.isLetter || $0.isNumber
                          || $0 == "-" || $0 == "_" || $0 == "."
                  }) else { return false }
        }
        let ext = (parts.last as NSString?)?.pathExtension
            .lowercased() ?? ""
        return allowedExtensions.contains(ext)
    }

    struct BuildResult {
        var slug: String
        var relativePath: String
        var files: [String]
        var totalBytes: Int
    }

    /// Tulis proyek nyata ke workspace websites/<slug>/.
    /// files: path relatif -> isi teks. Wajib index.html.
    static func build(slug rawSlug: String,
                      files: [String: String]) throws -> BuildResult {
        let slug = slugify(rawSlug)
        guard files.count >= 1, files.count <= maxFiles else {
            throw err("jumlah file harus 1-\(maxFiles).")
        }
        guard files.keys.contains("index.html") else {
            throw err("proyek wajib punya index.html.")
        }
        var total = 0
        for (path, content) in files {
            guard isSafeProjectFile(path) else {
                throw err("path file tidak aman/ditolak: \(path)")
            }
            guard content.utf8.count <= maxFileBytes else {
                throw err("file \(path) melewati cap 512KB.")
            }
            total += content.utf8.count
        }
        guard total <= maxTotalBytes else {
            throw err("total proyek melewati cap 2MB.")
        }
        try DiskGuard.requireFree(neededBytes: Int64(total))
        let generation = PersistenceStore.currentRestoreGeneration
        let baseRel = "websites/\(slug)"
        // Resolve semua target sebelum mutasi (anti traversal
        // kanonik WorkspaceFS, symlink keluar ditolak).
        var targets: [(String, URL, String)] = []
        for (path, content) in files.sorted(by: { $0.key < $1.key }) {
            targets.append((path,
                            try WorkspaceFS.resolveSafeURL(
                                "\(baseRel)/\(path)"),
                            content))
        }
        let manifestURL = try WorkspaceFS.resolveSafeURL(
            "\(baseRel)/.bays-website.json")
        let pointerURL = try WorkspaceFS.resolveSafeURL(
            "websites/.last.json")
        let manifest: [String: Any] = [
            "slug": slug,
            "files": targets.map(\.0),
            "totalBytes": total,
            "updatedAt": ISO8601DateFormatter().string(from: Date()),
        ]
        let manifestData = try JSONSerialization.data(
            withJSONObject: manifest, options: [.sortedKeys])
        let pointerData = try JSONSerialization.data(
            withJSONObject: ["slug": slug,
                             "path": baseRel] as [String: Any],
            options: [.sortedKeys])
        try WorkspaceFS.mutate(generation: generation) {
            for (_, url, content) in targets {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try content.write(to: url, atomically: true,
                                  encoding: .utf8)
            }
            try manifestData.write(to: manifestURL, options: .atomic)
            try pointerData.write(to: pointerURL, options: .atomic)
        }
        return BuildResult(slug: slug, relativePath: baseRel,
                           files: targets.map(\.0),
                           totalBytes: total)
    }

    static func lastProject() -> (slug: String, indexURL: URL,
                                  dirURL: URL)? {
        guard let pointer = try? WorkspaceFS.resolveSafeURL(
                "websites/.last.json"),
              let data = try? Data(contentsOf: pointer),
              let obj = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any],
              let slug = obj["slug"] as? String,
              let dir = try? WorkspaceFS.resolveSafeURL(
                "websites/\(slugify(slug))") else { return nil }
        let index = dir.appendingPathComponent("index.html")
        guard FileManager.default.fileExists(atPath: index.path)
        else { return nil }
        return (slugify(slug), index, dir)
    }

    static func listProjects() -> [String] {
        guard let dir = try? WorkspaceFS.resolveSafeURL("websites"),
              let items = try? FileManager.default
                .contentsOfDirectory(atPath: dir.path) else { return [] }
        return items.filter { !$0.hasPrefix(".") }.sorted()
    }

    /// Export proyek sebagai ZIP (stored, tanpa kompresi)
    /// yang bisa dibagikan; ditulis ke websites/<slug>.zip.
    static func exportZip(slug rawSlug: String) throws -> URL {
        let slug = slugify(rawSlug)
        let dir = try WorkspaceFS.resolveSafeURL("websites/\(slug)")
        let fm = FileManager.default
        guard fm.fileExists(atPath:
                dir.appendingPathComponent("index.html").path) else {
            throw err("proyek \(slug) tidak ditemukan.")
        }
        var entries: [(String, Data)] = []
        if let walker = fm.enumerator(at: dir,
                                      includingPropertiesForKeys: nil) {
            for case let url as URL in walker {
                var isDir: ObjCBool = false
                fm.fileExists(atPath: url.path, isDirectory: &isDir)
                if isDir.boolValue { continue }
                let name = String(url.path.dropFirst(dir.path.count + 1))
                if name.hasPrefix(".") { continue }
                guard let data = try? Data(contentsOf: url),
                      data.count <= maxFileBytes else { continue }
                entries.append(("\(slug)/\(name)", data))
            }
        }
        guard !entries.isEmpty else { throw err("proyek kosong.") }
        let zip = ZipStore168.make(entries: entries
            .sorted { $0.0 < $1.0 })
        let generation = PersistenceStore.currentRestoreGeneration
        let out = try WorkspaceFS.resolveSafeURL(
            "websites/\(slug).zip")
        try WorkspaceFS.mutate(generation: generation) {
            try zip.write(to: out, options: .atomic)
        }
        return out
    }

    static func err(_ message: String) -> NSError {
        NSError(domain: "website168", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// Penulis ZIP stored-method murni (CRC32 + local/central
/// header). Cukup untuk export proyek teks kecil.
enum ZipStore168 {
    static func make(entries: [(String, Data)]) -> Data {
        var out = Data()
        var central = Data()
        for (name, data) in entries {
            let nameData = Data(name.utf8)
            let crc = crc32(data)
            let offset = UInt32(out.count)
            func u16(_ v: UInt16) {
                withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
            }
            func u32(_ v: UInt32) {
                withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
            }
            u32(0x04034b50); u16(20); u16(0x0800); u16(0)
            u16(0); u16(0x21) // waktu/tanggal DOS tetap 1980-01-01
            u32(crc); u32(UInt32(data.count)); u32(UInt32(data.count))
            u16(UInt16(nameData.count)); u16(0)
            out.append(nameData); out.append(data)

            func c16(_ v: UInt16) {
                withUnsafeBytes(of: v.littleEndian) { central.append(contentsOf: $0) }
            }
            func c32(_ v: UInt32) {
                withUnsafeBytes(of: v.littleEndian) { central.append(contentsOf: $0) }
            }
            c32(0x02014b50); c16(20); c16(20); c16(0x0800); c16(0)
            c16(0); c16(0x21); c32(crc)
            c32(UInt32(data.count)); c32(UInt32(data.count))
            c16(UInt16(nameData.count)); c16(0); c16(0); c16(0); c16(0)
            c32(0); c32(offset)
            central.append(nameData)
        }
        let centralOffset = UInt32(out.count)
        out.append(central)
        func e16(_ v: UInt16) {
            withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
        }
        func e32(_ v: UInt32) {
            withUnsafeBytes(of: v.littleEndian) { out.append(contentsOf: $0) }
        }
        e32(0x06054b50); e16(0); e16(0)
        e16(UInt16(entries.count)); e16(UInt16(entries.count))
        e32(UInt32(central.count)); e32(centralOffset); e16(0)
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc >> 1)
                    ^ (0xEDB8_8320 & (0 &- (crc & 1)))
            }
        }
        return crc ^ 0xFFFF_FFFF
    }
}

// MARK: - AI lokal nyata (NaturalLanguage Apple, offline)

enum LocalIntelligence168 {
    /// Ringkasan ekstraktif: skor kalimat dari frekuensi kata
    /// isi, ambil top-N urutan asli. Murni on-device.
    static func extractiveSummary(_ text: String,
                                  maxSentences: Int = 3) -> String {
        let sentences = splitSentences(text)
        guard sentences.count > maxSentences else {
            return sentences.joined(separator: " ")
        }
        var freq: [String: Int] = [:]
        for s in sentences {
            for w in contentWords(s) { freq[w, default: 0] += 1 }
        }
        let scored = sentences.enumerated().map { i, s -> (Int, Double) in
            let words = contentWords(s)
            let score = words.isEmpty ? 0
                : Double(words.reduce(0) { $0 + (freq[$1] ?? 0) })
                    / Double(words.count)
            // Bonus posisi awal (lead bias ringkasan berita).
            return (i, score + (i == 0 ? 0.5 : 0))
        }
        let top = scored.sorted { $0.1 > $1.1 }
            .prefix(max(1, maxSentences)).map(\.0).sorted()
        return top.map { sentences[$0] }.joined(separator: " ")
    }

    static func keywords(_ text: String, limit: Int = 8) -> [String] {
        var freq: [String: Int] = [:]
        for w in contentWords(text) { freq[w, default: 0] += 1 }
        return freq.sorted {
            $0.value != $1.value ? $0.value > $1.value
                : $0.key < $1.key
        }.prefix(limit).map(\.key)
    }

    /// Kemiripan semantik: NLEmbedding kalimat (Apple,
    /// on-device) bila tersedia; fallback kosinus TF leksikal
    /// untuk bahasa tanpa embedding (mis. Indonesia).
    static func similarity(_ a: String, _ b: String)
        -> (score: Double, method: String) {
        if let embedding = NLEmbedding.sentenceEmbedding(
                for: .english) {
            let distance = embedding.distance(
                between: a, and: b, distanceType: .cosine)
            if distance.isFinite {
                return (max(0, min(1, 1 - distance / 2)),
                        "NLEmbedding Apple on-device")
            }
        }
        return (lexicalCosine(a, b), "kosinus TF leksikal on-device")
    }

    static func lexicalCosine(_ a: String, _ b: String) -> Double {
        func vector(_ text: String) -> [String: Double] {
            var v: [String: Double] = [:]
            for w in contentWords(text) { v[w, default: 0] += 1 }
            return v
        }
        let va = vector(a), vb = vector(b)
        guard !va.isEmpty, !vb.isEmpty else { return 0 }
        let dot = va.reduce(0.0) { $0 + $1.value * (vb[$1.key] ?? 0) }
        let na = sqrt(va.values.reduce(0) { $0 + $1 * $1 })
        let nb = sqrt(vb.values.reduce(0) { $0 + $1 * $1 })
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na * nb)
    }

    /// Sentimen on-device via NLTagger (skor -1..1) bila
    /// skema tersedia; nil = tidak tersedia di perangkat.
    static func sentiment(_ text: String) -> Double? {
        let tagger = NLTagger(tagSchemes: [.sentimentScore])
        tagger.string = text
        let (tag, _) = tagger.tag(
            at: text.startIndex, unit: .paragraph,
            scheme: .sentimentScore)
        guard let raw = tag?.rawValue, let value = Double(raw)
        else { return nil }
        return value
    }

    static func splitSentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit: .sentence)
        tokenizer.string = text
        var out: [String] = []
        tokenizer.enumerateTokens(
            in: text.startIndex..<text.endIndex) { range, _ in
            let s = String(text[range])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if s.count >= 12 { out.append(s) }
            return true
        }
        return out.isEmpty
            ? [text.trimmingCharacters(in: .whitespacesAndNewlines)]
            : out
    }

    static let stopwords: Set<String> = [
        "yang", "dan", "di", "ke", "dari", "untuk", "dengan",
        "ini", "itu", "adalah", "pada", "tidak", "akan", "juga",
        "atau", "dalam", "sebagai", "oleh", "telah", "dapat",
        "the", "a", "an", "and", "or", "of", "to", "in", "is",
        "are", "for", "with", "on", "that", "this", "it", "as",
    ]

    static func contentWords(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopwords.contains($0) }
    }
}

// MARK: - Local Model Manager (katalog + unduhan terverifikasi)

struct LocalModel168: Identifiable, Equatable {
    var id: String
    var name: String
    var fileName: String
    var downloadURL: String
    var sizeLabel: String
    var ramLabel: String
    var license: String
    var sourceLabel: String
    var minBytes: Int64
    var maxBytes: Int64
    var note: String
}

enum LocalModelCatalog168 {
    /// Terverifikasi 2026-12-24 dari halaman repo Hugging Face
    /// bartowski/Qwen2.5-0.5B-Instruct-GGUF (base resmi
    /// Qwen/Qwen2.5-0.5B-Instruct, license apache-2.0,
    /// Q4_K_M 0.40GB). Model diunduh terpisah sesudah install,
    /// TIDAK dibundel ke IPA.
    static let models: [LocalModel168] = [
        LocalModel168(
            id: "qwen25-05b-q4km",
            name: "Qwen2.5 0.5B Instruct Q4_K_M (GGUF)",
            fileName: "Qwen2.5-0.5B-Instruct-Q4_K_M.gguf",
            downloadURL: "https://huggingface.co/bartowski/"
                + "Qwen2.5-0.5B-Instruct-GGUF/resolve/main/"
                + "Qwen2.5-0.5B-Instruct-Q4_K_M.gguf",
            sizeLabel: "±0,40 GB",
            ramLabel: "RAM ±1,1 GB saat inferensi",
            license: "Apache-2.0",
            sourceLabel: "Hugging Face bartowski (base Qwen resmi)",
            minBytes: 300_000_000,
            maxBytes: 550_000_000,
            note: "SLM chat kecil. Runtime GGUF (llama.cpp) "
                + "belum terintegrasi: sesudah unduh, status "
                + "BLOCKED runtime sampai adapter terbukti."),
        LocalModel168(
            id: "qwen25-05b-q3km",
            name: "Qwen2.5 0.5B Instruct Q3_K_M (GGUF)",
            fileName: "Qwen2.5-0.5B-Instruct-Q3_K_M.gguf",
            downloadURL: "https://huggingface.co/bartowski/"
                + "Qwen2.5-0.5B-Instruct-GGUF/resolve/main/"
                + "Qwen2.5-0.5B-Instruct-Q3_K_M.gguf",
            sizeLabel: "±0,37 GB",
            ramLabel: "RAM ±1,0 GB saat inferensi",
            license: "Apache-2.0",
            sourceLabel: "Hugging Face bartowski (base Qwen resmi)",
            minBytes: 280_000_000,
            maxBytes: 520_000_000,
            note: "Lebih kecil, kualitas di bawah Q4_K_M. "
                + "Runtime GGUF belum terintegrasi (BLOCKED)."),
    ]

    static func model(id: String) -> LocalModel168? {
        models.first { $0.id == id }
    }

    static func modelsDirectory() throws -> URL {
        try WorkspaceFS.resolveSafeURL("local-models")
    }

    static func fileURL(for model: LocalModel168) throws -> URL {
        try WorkspaceFS.resolveSafeURL(
            "local-models/\(model.fileName)")
    }

    /// Status terunduh + verifikasi magic GGUF + ukuran.
    static func installedInfo(_ model: LocalModel168)
        -> (installed: Bool, bytes: Int64, valid: Bool) {
        guard let url = try? fileURL(for: model),
              let attrs = try? FileManager.default
                .attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return (false, 0, false)
        }
        let bytes = size.int64Value
        var magicOK = false
        if let handle = try? FileHandle(forReadingFrom: url) {
            let head = handle.readData(ofLength: 4)
            try? handle.close()
            magicOK = head == Data("GGUF".utf8)
        }
        let valid = magicOK
            && bytes >= model.minBytes && bytes <= model.maxBytes
        return (true, bytes, valid)
    }

    static func sha256Hex(ofFile url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url)
        else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = handle.readData(ofLength: 1 << 20)
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize()
            .map { String(format: "%02x", $0) }.joined()
    }

    static let selectedModelKey = "bays_local_model_selected168"
    static var selectedModelID: String {
        get { UserDefaults.standard.string(
            forKey: selectedModelKey) ?? "" }
        set { UserDefaults.standard.set(newValue,
                                        forKey: selectedModelKey) }
    }
}

// MARK: - Adapter provider gambar (OpenAI-compatible)

enum ImageProvider168 {
    static let keychainAccount = "bays-image-provider-key168"
    static let baseURLKey = "bays_image_provider_base_url168"
    static let modelKey = "bays_image_provider_model168"

    static var baseURL: String {
        let saved = UserDefaults.standard.string(forKey: baseURLKey)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? "https://api.openai.com/v1" : saved
    }
    static var modelName: String {
        let saved = UserDefaults.standard.string(forKey: modelKey)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return saved.isEmpty ? "gpt-image-1" : saved
    }
    static var hasAPIKey: Bool {
        !(KeychainStore.loadStatus(account: keychainAccount)
            .value ?? "").isEmpty
    }

    /// Generate gambar nyata via provider OpenAI-compatible.
    /// Tanpa API key = error unavailable jujur, bukan gambar
    /// palsu. Hasil disimpan ke workspace images/.
    static func generate(prompt: String, size: String)
        async -> (String, Bool) {
        guard let key = KeychainStore.loadStatus(
                account: keychainAccount).value, !key.isEmpty else {
            return ("IMAGE_PROVIDER_UNAVAILABLE: belum ada API key "
                + "provider gambar. Isi di sheet Website & AI Lokal "
                + "> Provider Gambar (tersimpan Keychain). "
                + "Tidak ada gambar yang dibuat.", true)
        }
        guard let url = URL(string: baseURL
                .trimmingCharacters(in: CharacterSet(
                    charactersIn: "/")) + "/images/generations"),
              url.scheme == "https" else {
            return ("IMAGE_PROVIDER_CONFIG_INVALID: base URL harus https.",
                    true)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("Bearer \(key)",
                         forHTTPHeaderField: "Authorization")
        request.setValue("application/json",
                         forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "model": modelName,
            "prompt": String(prompt.prefix(2000)),
            "size": size.isEmpty ? "1024x1024" : size,
            "n": 1,
        ]
        request.httpBody = try? JSONSerialization.data(
            withJSONObject: body)
        do {
            let (data, response) = try await URLSession.shared
                .data(for: request)
            let status = (response as? HTTPURLResponse)?
                .statusCode ?? 0
            guard (200...299).contains(status) else {
                return ("IMAGE_PROVIDER_HTTP_\(status): "
                    + String(decoding: data.prefix(400),
                             as: UTF8.self), true)
            }
            guard let obj = try? JSONSerialization.jsonObject(
                    with: data) as? [String: Any],
                  let first = (obj["data"] as? [[String: Any]])?.first
            else {
                return ("IMAGE_PROVIDER_BAD_RESPONSE: format "
                    + "respons tidak dikenal.", true)
            }
            let imageData: Data
            if let b64 = first["b64_json"] as? String,
               let decoded = Data(base64Encoded: b64) {
                imageData = decoded
            } else if let urlString = first["url"] as? String,
                      let imageURL = URL(string: urlString),
                      imageURL.scheme == "https" {
                let (downloaded, _) = try await URLSession.shared
                    .data(from: imageURL)
                imageData = downloaded
            } else {
                return ("IMAGE_PROVIDER_BAD_RESPONSE: tidak ada "
                    + "b64_json/url gambar.", true)
            }
            guard imageData.count > 1024,
                  imageData.count <= 12 * 1024 * 1024 else {
                return ("IMAGE_PROVIDER_BAD_SIZE: "
                    + "\(imageData.count) byte.", true)
            }
            let stamp = Int(Date().timeIntervalSince1970)
            let rel = "images/img-\(stamp).png"
            let generation = PersistenceStore
                .currentRestoreGeneration
            let target = try WorkspaceFS.resolveSafeURL(rel)
            try WorkspaceFS.mutate(generation: generation) {
                try FileManager.default.createDirectory(
                    at: target.deletingLastPathComponent(),
                    withIntermediateDirectories: true)
                try imageData.write(to: target, options: .atomic)
            }
            return ("Gambar dibuat provider \(modelName) dan "
                + "tersimpan: \(rel) (\(imageData.count) byte). "
                + "Buka Files > bays > AgentWorkspace > images.",
                    false)
        } catch {
            return ("IMAGE_PROVIDER_ERROR: "
                + error.localizedDescription, true)
        }
    }
}
