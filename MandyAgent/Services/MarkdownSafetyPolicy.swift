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
        var used = 0
        for scalar in s.unicodeScalars {
            let n = String(scalar).utf8.count
            if used + n > budget { break }
            out.unicodeScalars.append(scalar)
            used += n
        }
        return out + marker
    }

    /// Proyeksi display: cap 128KB, gambar markdown/HTML menjadi chip
    /// teks statis (0 fetch jaringan/file), link interaktif maks 100,
    /// nesting list/blockquote maks 8, bidi dibuang. Isi blok kode
    /// tidak ditransformasi. Linear per baris, tanpa regex eksponensial.
    nonisolated static func displayProjection(_ text: String) -> String {
        let capped = capWithMarker(
            text, maxBytes: maxRenderBytes,
            marker: "\n\n\u{2026}[MARKDOWN_TRUNCATED: 128 KB ditampilkan]")
        var linkCount = 0
        var inCode = false
        var outLines: [String] = []
        outLines.reserveCapacity(min(capped.count / 40 + 1, 4_096))
        for rawLine in capped.components(separatedBy: "\n") {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                inCode.toggle()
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
        return outLines.joined(separator: "\n")
    }

    private nonisolated static func replaceImages(in line: String) -> String {
        var out = line
        // ![alt](url) -> chip statis; tidak pernah di-fetch.
        if let regex = try? NSRegularExpression(pattern: #"!\[([^\]]*)\]\([^)]*\)"#) {
            let ns = out as NSString
            let matches = regex.matches(in: out, range: NSRange(location: 0, length: ns.length))
            for match in matches.reversed() {
                let alt = match.numberOfRanges > 1
                    ? ns.substring(with: match.range(at: 1)) : ""
                let chip = "[Gambar eksternal ditahan: "
                    + PersistenceStore.capUTF8(alt, maxBytes: maxImageAltBytes)
                    + " \u{2014} MARKDOWN_REMOTE_IMAGE_BLOCKED]"
                out = (out as NSString).replacingCharacters(in: match.range, with: chip)
            }
        }
        if out.lowercased().contains("<img") {
            if let regex = try? NSRegularExpression(
                pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive]) {
                out = regex.stringByReplacingMatches(
                    in: out,
                    range: NSRange(out.startIndex..., in: out),
                    withTemplate: "[Gambar eksternal ditahan: \u{2014} MARKDOWN_REMOTE_IMAGE_BLOCKED]")
            }
        }
        return out
    }

    private nonisolated static func capLinks(in line: String, count: inout Int) -> String {
        guard line.contains("]("),
              let regex = try? NSRegularExpression(pattern: #"\[([^\]]*)\]\(([^)]*)\)"#)
        else { return line }
        let ns = line as NSString
        let matches = regex.matches(in: line, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return line }
        var out = line
        // Dari belakang agar range tetap valid; hitung dari depan.
        var keep: [Bool] = []
        for _ in matches {
            count += 1
            keep.append(count <= maxInlineLinks)
        }
        for (idx, match) in matches.enumerated().reversed() where !keep[idx] {
            let label = match.numberOfRanges > 1
                ? ns.substring(with: match.range(at: 1)) : ""
            out = (out as NSString).replacingCharacters(in: match.range, with: label)
        }
        return out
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
