import Foundation

/// Ronde 21 (keputusan Carbon, audit Mandy): permukaan chat Markdown
/// me-render seluruh output LLM termasuk hasil baca web yang tainted.
/// Kebijakan ini fail-closed untuk klik link + sintaks gambar, dan
/// degradasi berbatas untuk ukuran render. Hanya proyeksi tampilan yang
/// dipotong; ChatMessage.content tersimpan tidak pernah diubah di sini.
enum MarkdownSafetyPolicy {
    static let maxURLBytes = 2_048
    static let maxRenderBytes = 131_072
    static let maxBlocks = 400
    static let maxNestingDepth = 8
    static let maxTableRows = 100
    static let maxTableCols = 16
    static let maxTableCellBytes = 1_024
    static let maxCodeBlockBytes = 65_536
    static let maxInlineLinks = 100
    static let maxImageAltBytes = 120
    static let auditPreviewBytes = 160

    // MARK: - Klik link (fail-closed)

    /// nil = boleh dibuka; selain itu kode MARKDOWN_* penolakan.
    /// Urutan: panjang -> karakter tak aman -> skema -> userinfo ->
    /// host privat -> secret. Host privat memakai validator yang sama
    /// dengan tool web (LocalTools.isPrivateHost: shorthand inet_aton,
    /// oktal/hex/desimal, IPv4-mapped, .local/.internal, CGNAT, dll).
    /// Secret: tidak ada registry nilai secret aktif di app; deteksi
    /// memakai pola Sentinel (containsRawSecret) + placeholder
    /// {{SECRET:...}}/{{SURROGATE:...}} yang belum ter-resolve.
    nonisolated static func evaluateLink(_ url: URL) -> String? {
        let raw = url.absoluteString
        guard raw.utf8.count >= 1, raw.utf8.count <= maxURLBytes else {
            return "MARKDOWN_URL_TOO_LONG"
        }
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            if v <= 0x1F || v == 0x7F
                || (0x202A...0x202E).contains(v)
                || (0x2066...0x2069).contains(v) {
                return "MARKDOWN_URL_UNSAFE_CHARS"
            }
        }
        guard let comps = URLComponents(string: raw),
              let scheme = comps.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else {
            return "MARKDOWN_SCHEME_BLOCKED"
        }
        if comps.user != nil || comps.password != nil {
            return "MARKDOWN_USERINFO_BLOCKED"
        }
        guard let host = comps.host, !host.isEmpty,
              !LocalTools.isPrivateHost(host) else {
            return "MARKDOWN_PRIVATE_HOST_BLOCKED"
        }
        if raw.contains("{{SECRET:") || raw.contains("{{SURROGATE:")
            || PhysicalAndSecurityGovernor.containsRawSecret(raw) {
            return "MARKDOWN_SECRET_EXFIL_BLOCKED"
        }
        return nil
    }

    /// Preview audit: secret teredaksi Sentinel, cap 160B UTF-8.
    nonisolated static func auditPreview(_ url: URL) -> String {
        PersistenceStore.capUTF8(
            PhysicalAndSecurityGovernor.redactForLog(url.absoluteString),
            maxBytes: auditPreviewBytes)
    }

    // MARK: - Proyeksi tampilan berbatas

    nonisolated static func stripBidi(_ s: String) -> String {
        // RONDE63_STRIPBIDI_FASTPATH: tanpa scalar bidi = tanpa alokasi.
        guard s.unicodeScalars.contains(where: {
            (0x202A...0x202E).contains($0.value)
                || (0x2066...0x2069).contains($0.value)
        }) else { return s }
        var out = String.UnicodeScalarView()
        for scalar in s.unicodeScalars {
            let v = scalar.value
            if (0x202A...0x202E).contains(v) || (0x2066...0x2069).contains(v) {
                continue
            }
            out.append(scalar)
        }
        return String(out)
    }

    /// Potong UTF-8 di batas scalar dengan marker di dalam budget.
    nonisolated static func capWithMarker(_ s: String, maxBytes: Int, marker: String) -> String {
        guard s.utf8.count > maxBytes else { return s }
        let budget = max(0, maxBytes - marker.utf8.count)
        var out = ""
        // RONDE64_CAP_SCALAR_BYTES: hitung byte dari nilai scalar,
        // tanpa alokasi String per scalar (dulu +-128 ribu alokasi
        // per flush teks oversize).
        out.reserveCapacity(min(budget, s.utf8.count))
        var used = 0
        for scalar in s.unicodeScalars {
            let v = scalar.value
            let n = v < 0x80 ? 1 : v < 0x800 ? 2 : v < 0x10000 ? 3 : 4
            if used + n > budget { break }
            out.unicodeScalars.append(scalar)
            used += n
        }
        return out + marker
    }

    /// RONDE71_JOIN_BEFORE_CAP: ekuivalen persis
    /// capWithMarker(lines.joined(separator: "\n"), ...) tanpa
    /// mengalokasi gabungan penuh dulu. Dulu blok kode 128 KB
    /// di-join utuh lalu di-cap 64 KB tiap parse/flush streaming,
    /// dan outLines proyeksi (ekspansi chip gambar bisa jauh di
    /// atas cap render) di-join utuh sebelum cap. Kini total byte
    /// dihitung tanpa alokasi (berhenti begitu melewati cap, jadi
    /// tidak overflow), gabungan hanya dibuat bila total <= cap,
    /// dan jalur truncasi menyalin prefix per scalar sampai budget
    /// cap-marker persis seperti capWithMarker (separator "\n"
    /// antar baris ikut dihitung, batas scalar sama).
    nonisolated static func capJoinedLines71(
        _ lines: [String], maxBytes: Int, marker: String
    ) -> String {
        var total71 = max(0, lines.count - 1)
        for line in lines {
            total71 += line.utf8.count
            if total71 > maxBytes { break }
        }
        guard total71 > maxBytes else {
            return lines.joined(separator: "\n")
        }
        let budget71 = max(0, maxBytes - marker.utf8.count)
        var out71 = ""
        out71.reserveCapacity(budget71)
        var used71 = 0
        for (index71, line) in lines.enumerated() {
            if index71 > 0 {
                if used71 + 1 > budget71 { return out71 + marker }
                out71.append("\n")
                used71 += 1
            }
            for scalar in line.unicodeScalars {
                let v = scalar.value
                let n = v < 0x80 ? 1 : v < 0x800 ? 2 : v < 0x10000 ? 3 : 4
                if used71 + n > budget71 { return out71 + marker }
                out71.unicodeScalars.append(scalar)
                used71 += n
            }
        }
        return out71 + marker
    }

    /// Proyeksi display: cap 128KB, gambar markdown/HTML menjadi chip
    /// teks statis (0 fetch jaringan/file), link interaktif maks 100,
    /// nesting list/blockquote maks 8, bidi dibuang. Isi blok kode
    /// tidak ditransformasi. Linear per baris, tanpa regex eksponensial.
    nonisolated static func displayProjection(_ text: String) -> String {
        // RONDE68_CRLF_PREFIX_CAP: prefix mentah dibatasi DULU
        // (2*cap+4 byte), baru CRLF dinormalisasi dan di-cap.
        // Dulu teks raksasa (output tool/web) disalin utuh oleh
        // replacingOccurrences sebelum cap 128 KB. Ekuivalen:
        // normalisasi CRLF menyusutkan maks separuh byte, jadi
        // prefix 2*cap+4 selalu memuat >cap byte ternormalisasi
        // (marker truncasi tetap muncul) dan >=cap-marker byte
        // pertama yang sama; \r terbelah di ekor prefix berada
        // di posisi >=cap, di luar budget cap-marker.
        // RONDE64_CRLF_NORMALIZE: CRLF dinormalisasi sebelum
        // parse; hanya proyeksi tampilan, teks asli tidak diubah.
        let prefix68 = capWithMarker(
            text, maxBytes: maxRenderBytes * 2 + 4, marker: "")
        let normalized64 = prefix68.contains("\r\n")
            ? prefix68.replacingOccurrences(of: "\r\n", with: "\n")
            : prefix68
        let capped = capWithMarker(
            normalized64, maxBytes: maxRenderBytes,
            marker: "\n\n\u{2026}[MARKDOWN_TRUNCATED: 128 KB ditampilkan]")
        var linkCount = 0
        var inCode = false
        // RONDE68_FENCE_SYNC: klasifikasi fence WAJIB sama dengan
        // parseBlocks63 ronde67 (karakter+panjang pembuka, penutup
        // tanpa info, info backtick menolak backtick). Dulu toggle
        // ``` naif di sini: isi blok ````/~~~ ditransformasi
        // (gambar/link/bidi) dan prosa sesudah penutup aslinya
        // dianggap kode sehingga lolos cap gambar/link.
        var fenceChar68: Character = "`"
        var fenceLen68 = 0
        var outLines: [String] = []
        outLines.reserveCapacity(min(capped.count / 40 + 1, 4_096))
        for rawLine in capped.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            var fenceRun68 = 0
            var fenceKind68: Character = "`"
            if let first68 = trimmed.first,
               first68 == "`" || first68 == "~" {
                fenceKind68 = first68
                fenceRun68 = trimmed.prefix(while: { $0 == first68 }).count
            }
            let fenceRest68 = fenceRun68 >= 3
                ? String(trimmed.dropFirst(fenceRun68))
                    .trimmingCharacters(in: .whitespaces)
                : ""
            let isFence68 = fenceRun68 >= 3 && (inCode
                ? fenceKind68 == fenceChar68 && fenceRun68 >= fenceLen68
                    && fenceRest68.isEmpty
                : fenceKind68 == "~" || !fenceRest68.contains("`"))
            if isFence68 {
                if inCode {
                    inCode = false
                    fenceLen68 = 0
                } else {
                    inCode = true
                    fenceChar68 = fenceKind68
                    fenceLen68 = fenceRun68
                }
                outLines.append(rawLine)
                continue
            }
            if inCode {
                outLines.append(rawLine)
                continue
            }
            var line = stripBidi(rawLine)
            line = replaceImages(in: line)
            line = capLinks(in: line, count: &linkCount)
            line = flattenNesting(line)
            outLines.append(line)
        }
        // RONDE62_MARKDOWN_OUTPUT_BUDGET: ekspansi chip gambar tidak
        // boleh melewati cap render; marker sama seperti truncasi input.
        return capJoinedLines71(
            outLines,
            maxBytes: maxRenderBytes + 128,
            marker: "\n\n\u{2026}[MARKDOWN_TRUNCATED: 128 KB ditampilkan]")
    }

    // RONDE62_MARKDOWN_SINGLE_PASS: regex dikompilasi sekali, bukan
    // per baris; penggantian satu lintasan (linear), bukan salin
    // seluruh baris per match (kuadratik pada baris padat pola).
    private nonisolated static let imageRegex62 =
        try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#)
    private nonisolated static let htmlImageRegex62 =
        try? NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])
    private nonisolated static let linkRegex62 =
        try? NSRegularExpression(pattern: #"\[([^\]]*)\]\(([^)]*)\)"#)

    private nonisolated static func replaceImages(in line: String) -> String {
        var out = line
        // ![alt](url) -> chip statis; tidak pernah di-fetch.
        // RONDE62_MARKDOWN_SINGLE_PASS
        if line.contains("!["), let regex = imageRegex62 {
            let ns = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var built = ""
                built.reserveCapacity(min(line.utf8.count + matches.count * 64,
                                          maxRenderBytes))
                var cursor = 0
                for match in matches {
                    if match.range.location > cursor {
                        built += ns.substring(with: NSRange(
                            location: cursor,
                            length: match.range.location - cursor))
                    }
                    let alt = match.numberOfRanges > 1
                        ? ns.substring(with: match.range(at: 1)) : ""
                    built += "[Gambar eksternal ditahan: "
                        + PersistenceStore.capUTF8(alt, maxBytes: maxImageAltBytes)
                        + " \u{2014} MARKDOWN_REMOTE_IMAGE_BLOCKED]"
                    cursor = match.range.location + match.range.length
                }
                if cursor < ns.length { built += ns.substring(from: cursor) }
                out = built
            }
        }
        if out.range(of: "<img", options: .caseInsensitive) != nil,
           let regex = htmlImageRegex62 {
            out = regex.stringByReplacingMatches(
                in: out,
                range: NSRange(out.startIndex..., in: out),
                withTemplate: "[Gambar eksternal ditahan: \u{2014} MARKDOWN_REMOTE_IMAGE_BLOCKED]")
        }
        return out
    }

    private nonisolated static func capLinks(in line: String, count: inout Int) -> String {
        guard line.contains("]("), let regex = linkRegex62 else { return line }
        let ns = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }
        // RONDE62_MARKDOWN_SINGLE_PASS: satu lintasan dari depan;
        // link ke-101 dst menjadi label polos, output identik.
        var built = ""
        built.reserveCapacity(min(line.utf8.count, maxRenderBytes))
        var cursor = 0
        for match in matches {
            count += 1
            if match.range.location > cursor {
                built += ns.substring(with: NSRange(
                    location: cursor,
                    length: match.range.location - cursor))
            }
            if count <= maxInlineLinks {
                built += ns.substring(with: match.range)
            } else {
                built += match.numberOfRanges > 1
                    ? ns.substring(with: match.range(at: 1)) : ""
            }
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length { built += ns.substring(from: cursor) }
        return built
    }

    private nonisolated static func flattenNesting(_ line: String) -> String {
        // Blockquote bersarang: "> > > ..." diratakan ke maks 8 penanda.
        var rest = Substring(line)
        var quotes = 0
        while true {
            let t = rest.drop(while: { $0 == " " })
            if t.hasPrefix(">") {
                quotes += 1
                rest = t.dropFirst()
            } else {
                break
            }
        }
        if quotes > maxNestingDepth {
            return String(repeating: "> ", count: maxNestingDepth)
                + rest.trimmingCharacters(in: .whitespaces)
        }
        // Indentasi list: maks 8 level (2 spasi/level).
        let indent = line.prefix(while: { $0 == " " }).count
        if indent > maxNestingDepth * 2 {
            return String(repeating: " ", count: maxNestingDepth * 2)
                + String(line.dropFirst(indent))
        }
        return line
    }
}
