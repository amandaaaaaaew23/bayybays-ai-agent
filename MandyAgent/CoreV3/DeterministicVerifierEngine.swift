import Foundation

// Verifier deterministik: SATU-SATUNYA jalur V3 yang boleh menetapkan
// SUCCEEDED (di finalize). Jawaban LLM hanya klaim; URL/kutipan/jumlah
// kiriman wajib cocok output tool, duplikat & secret = gagal, auth
// wall = PAUSED. Murni fungsi input: tanpa jaringan/jam/acak.
// MARK: - DeterministicVerifierEngine (CoreV3)

enum DeterministicVerifierEngine {
    static let ronde31Marker = "ronde31-verifier-bound-positive-evidence"
    // MARK: Tipe laporan

    struct Report {
        var contract: WorkContract
        var verifiedSends: Int
        var duplicateMarkers: Int
        var secretLabels: [String]
        var claimedURLs: [String]
        var fabricatedURLs: [String]
        var checkedQuotes: Int
        var invalidQuotes: [String]
        var openToolErrors: Int
        var isPaused: Bool

        var passed: Bool { contract.verdict == .succeeded }
        var failedLabels: [String] {
            contract.evidence.filter { !$0.passed }.map(\.label)
        }
    }

    // MARK: API utama (dipakai AppStore)

    static func verify(goal: String, criteria: [String], toolTrace: [String], toolOutputs: [String], finalAnswer: String) -> WorkContract {
        let report = verifyDetailed(goal: goal, criteria: criteria, toolTrace: toolTrace, toolOutputs: toolOutputs,
                                    finalAnswer: finalAnswer)
        let contract = report.contract
        let safeGoal = PhysicalAndSecurityGovernor.redact(goal)
        let evidenceLine = contract.evidence.map { "\($0.label)=\($0.passed)" } .joined(separator: ";")
        // RONDE40_FIRE_FORGET_EPOCH: tangkap sinkron sebelum Task.
        let generation = PersistenceStore.currentRestoreGeneration
        Task {
            await SQLiteStoreEngine.shared.recordRun( id: contract.id.uuidString, goal: safeGoal,
                verdict: contract.verdict.rawValue, evidence: evidenceLine, generation: generation)
        }
        return contract
    }

    static func verifyDetailed(goal: String, criteria: [String], toolTrace: [String], toolOutputs: [String],
                               finalAnswer: String) -> Report {
        let base = DeterministicVerifier.verify( goal: goal, criteria: criteria, toolTrace: toolTrace,
            toolOutputs: toolOutputs, finalAnswer: finalAnswer)
        var evidence = base.evidence
        let joined = toolOutputs.joined(separator: "\n")
        let answer = finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines)

        // ronde31-verifier-bound-positive-evidence: SUCCEEDED wajib bukti
        // positif terikat run ini (trace + output substantif non-error +
        // jawaban). Output tanpa trace dianggap bukti run lama/tak terikat.
        let substantive = toolOutputs.contains {
            !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isErrorOutput($0) && !isPaused(toolOutputs: [$0])
        }
        let boundEvidence = !toolTrace.isEmpty && substantive && !answer.isEmpty
        evidence.append(.init( label: "Bukti positif terikat run",
            detail: boundEvidence ? "\(toolTrace.count) panggilan, \(toolOutputs.count) output"
                : "trace/output substantif/jawaban tidak lengkap atau tak terikat",
            passed: boundEvidence))

        let sends = verifiedSendCount(in: toolOutputs)
        let duplicates = duplicateCount(in: toolOutputs)
        evidence.append(.init( label: "Tanpa duplikat kirim", detail: "\(sends) kiriman terverifikasi, \(duplicates) duplikat",
            passed: duplicates == 0))

        if let claimed = claimedSendCount(in: answer) {
            evidence.append(.init( label: "Jumlah kiriman sesuai bukti", detail: "klaim \(claimed), terverifikasi \(sends)",
                passed: claimed == sends))
        } else if claimsSent(answer) {
            // ronde31: klaim kirim non-numerik pun wajib bukti kiriman.
            evidence.append(.init( label: "Jumlah kiriman sesuai bukti",
                detail: sends > 0 ? "klaim kirim, terverifikasi \(sends)" : "klaim kirim tanpa bukti output tool",
                passed: sends > 0))
        }

        let secretLabels = secretFindings(in: answer)
            + secretFindings(in: joined)
        let leaked = !secretLabels.isEmpty
            || PhysicalAndSecurityGovernor.containsRawSecret(answer)
            || PhysicalAndSecurityGovernor.containsRawSecret(joined)
        evidence.append(.init( label: "Tanpa secret mentah", detail: leaked
                ? "pola terdeteksi: \(Array(Set(secretLabels)).sorted().joined(separator: ", "))"
                : "bersih", passed: !leaked))

        let claimedURLs = extractURLs(answer)
        let provenURLs = Set(extractURLs(joined).map(normalizeURL))
        let fabricated = claimedURLs.filter {
            !provenURLs.contains(normalizeURL($0)) && !joined.contains($0)
        }
        if !claimedURLs.isEmpty {
            evidence.append(.init( label: "Sumber terverifikasi", detail: fabricated.isEmpty
                    ? "\(claimedURLs.count) URL cocok output tool"
                    : "URL tak terbukti: \(fabricated.prefix(3).joined(separator: ", "))", passed: fabricated.isEmpty))
        }

        let quotes = extractQuotes(answer).filter { $0.count >= 24 }
        let invalidQuotes = quotes.filter { !quoteValid($0, in: joined) }
        if !quotes.isEmpty {
            evidence.append(.init( label: "Kutipan terverifikasi", detail: invalidQuotes.isEmpty
                    ? "\(quotes.count) kutipan cocok teks sumber"
                    : "\(invalidQuotes.count) kutipan tidak ditemukan di sumber", passed: invalidQuotes.isEmpty))
        }

        let openErrors = openToolErrorCount(in: toolOutputs)
        evidence.append(.init( label: "Tanpa error tool terbuka", detail: openErrors == 0 ? "bersih" : "\(openErrors) error belum tertutup",
            passed: openErrors == 0))

        let placeholders = unresolvedPlaceholders(in: answer)
        if !placeholders.isEmpty {
            evidence.append(.init( label: "Tanpa placeholder", detail: "belum terisi: \(placeholders.prefix(3).joined(separator: ", "))",
                passed: false))
        }

        let dumpMarkers = ["untrusted_page_content", "FIND_RESULTS", "ACTION_RESULT", "submitted_verified:"]
        let dump = dumpMarkers.contains { answer.contains($0) }
        evidence.append(.init( label: "Laporan bersih", detail: dump ? "dump tool terdeteksi di jawaban" : "tanpa dump", passed: !dump))

        let paused = isPaused(toolOutputs: toolOutputs)
        let contract = finalize(goal: goal, criteria: criteria, evidence: evidence, paused: paused)
        return Report(contract: contract, verifiedSends: sends, duplicateMarkers: duplicates,
                      secretLabels: Array(Set(secretLabels)).sorted(), claimedURLs: claimedURLs, fabricatedURLs: fabricated,
                      checkedQuotes: quotes.count, invalidQuotes: invalidQuotes, openToolErrors: openErrors, isPaused: paused)
    }

    private static func finalize(goal: String, criteria: [String], evidence: [EvidenceItem], paused: Bool) -> WorkContract {
        let verdict: WorkVerdict
        if paused {
            verdict = .paused
        } else if !evidence.isEmpty && evidence.allSatisfy(\.passed) {
            verdict = .succeeded
        } else {
            verdict = .failed
        }
        return WorkContract(goal: goal, criteria: criteria, evidence: evidence, verdict: verdict)
    }

    // MARK: Deteksi pause / handoff manusia

    static func isPaused(toolOutputs: [String]) -> Bool {
        let joined = toolOutputs.joined(separator: "\n")
        let markers = ["AUTH_WALL", "Ambil Alih", "needs_human: true", "PAUSED_FOR_HUMAN", "human_handoff: true"]
        return markers.contains { joined.contains($0) }
    }

    // MARK: Duplikat & kiriman

    static func verifiedSendCount(in toolOutputs: [String]) -> Int {
        toolOutputs.reduce(0) { total, output in
            total + occurrences(of: "submitted_verified: true", in: output)
        }
    }

    static func duplicateCount(in toolOutputs: [String]) -> Int {
        var count = 0
        for output in toolOutputs {
            count += occurrences(of: "DUPLICATE", in: output)
            count += occurrences(of: "duplicate_submit: true", in: output)
            count += occurrences(of: "already_submitted: true", in: output)
        }
        var seen = Set<String>()
        for output in toolOutputs where output.contains("submitted_verified: true") {
            let key = normalizeWhitespace(output)
            if seen.contains(key) { count += 1 } else { seen.insert(key) }
        }
        return count
    }

    static func claimedSendCount(in answer: String) -> Int? {
        let patterns = [ "(\\d+)\\s*(?:kiriman|pesan terkirim|terkirim)", "terkirim\\s*(?:sebanyak\\s*)?(\\d+)",
            "(\\d+)\\s*(?:messages?|submissions?)\\s+(?:sent|submitted)", ]
        for pattern in patterns {
            if let match = firstCapture(pattern: pattern, in: answer), let value = Int(match) {
                return value
            }
        }
        return nil
    }

    // MARK: Error tool terbuka

    /// ronde31: error hanya tertutup sukses tool YANG SAMA sesudahnya;
    /// sukses tak terkait / tanpa identitas tool tidak menutup apa pun.
    static func openToolErrorCount(in toolOutputs: [String]) -> Int {
        var open: [String?] = []
        for output in toolOutputs {
            if isErrorOutput(output) {
                open.append(toolIdentity(in: output))
            } else if isSuccessOutput(output), let tool = toolIdentity(in: output),
                      let idx = open.firstIndex(where: { $0 == tool }) {
                open.remove(at: idx)
            }
        }
        return open.count
    }
    private static func toolIdentity(in output: String) -> String? {
        if let m = firstCapture(pattern: "(?:^|\\n)\\s*tool\\s*[:=]\\s*([A-Za-z0-9_.-]+)", in: output) { return m.lowercased() }
        if let m = firstCapture(pattern: "\"tool\"\\s*:\\s*\"([A-Za-z0-9_.-]+)\"", in: output) { return m.lowercased() }
        // Format "browser_chat_turn putaran 1 submitted_verified: true"
        let first = output.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
        if first.contains("_"), first.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) { return first.lowercased() }
        return nil
    }
    private static func claimsSent(_ answer: String) -> Bool {
        let a = answer.lowercased()
        let phrases = ["submitted_verified: true", "sudah terkirim", "berhasil dikirim", "pesan terkirim",
                       "kiriman terkirim", "telah dikirim", "sudah dikirim", "submitted successfully",
                       "sent successfully", "message sent", "submission submitted"]
        return phrases.contains { a.contains($0) }
    }
    private static func isErrorOutput(_ output: String) -> Bool {
        // ronde31: FAILED/ok:false menang atas ok:true dalam output sama.
        let markers = ["status: FAILED", "status:FAILED", "\"ok\": false", "\"ok\":false",
                       "ok: false", "Traceback (most recent call last)"]
        if markers.contains(where: { output.contains($0) }) { return true }
        if output.contains("error_code:") && !output.contains("error_code: NONE")
            && !output.contains("error_code: none") { return true }
        return false
    }
    private static func isSuccessOutput(_ output: String) -> Bool {
        guard !isErrorOutput(output) else { return false }
        let markers = ["submitted_verified: true", "error_code: NONE", "status: SUCCEEDED", "\"ok\": true", "\"ok\":true", "ok: true"]
        return markers.contains { output.contains($0) }
    }

    // MARK: Secret

    static func secretFindings(in text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let patterns: [(label: String, regex: String)] = [ ("openai-style key", "sk-[A-Za-z0-9_-]{16,}"),
            ("github token", "(ghp_|gho_|github_pat_)[A-Za-z0-9_]{16,}"), ("aws access key", "AKIA[0-9A-Z]{16}"),
            ("slack token", "xox[baprs]-[A-Za-z0-9-]{10,}"), ("google api key", "AIza[A-Za-z0-9_-]{20,}"),
            ("private key block", "-----BEGIN [A-Z ]*PRIVATE KEY-----"),
            ("jwt", "eyJ[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{10,}\\.[A-Za-z0-9_-]{5,}"),
            ("bearer token", "(?i)bearer\\s+[A-Za-z0-9._-]{20,}"), ("labelled secret",
             "(?i)(api[_-]?key|secret|password|passwd|access[_-]?token)\\s*[:=]\\s*[^\\s\"']{8,}"), ]
        var labels: [String] = []
        for (label, pattern) in patterns {
            for match in allMatches(pattern: pattern, in: text) {
                let lowered = match.lowercased()
                if lowered.contains("{{") || lowered.contains("redacted")
                    || text.contains("{{\(match)")
                    || lowered.contains("placeholder") || lowered.contains("example") {
                    continue
                }
                labels.append(label)
                break
            }
        }
        return labels
    }

    static func containsRawSecret(_ text: String) -> Bool {
        !secretFindings(in: text).isEmpty
            || PhysicalAndSecurityGovernor.containsRawSecret(text)
    }

    // MARK: URL & kutipan

    static func extractURLs(_ text: String) -> [String] {
        guard !text.isEmpty, let detector = try? NSDataDetector( types: NSTextCheckingResult.CheckingType.link.rawValue)
        else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<String>()
        var urls: [String] = []
        for match in detector.matches(in: text, range: range) {
            guard let raw = match.url?.absoluteString else { continue }
            let cleaned = trimURLTail(raw)
            guard cleaned.hasPrefix("http://") || cleaned.hasPrefix("https://")
            else { continue }
            if seen.insert(cleaned).inserted { urls.append(cleaned) }
        }
        return urls
    }

    static func trimURLTail(_ url: String) -> String {
        var out = url
        let tail: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "}", "\"", "'"]
        while let last = out.last, tail.contains(last) {
            if last == ")" && out.filter({ $0 == "(" }).count
                >= out.filter({ $0 == ")" }).count { break }
            out.removeLast()
        }
        return out
    }

    static func normalizeURL(_ url: String) -> String {
        var out = trimURLTail(url.trimmingCharacters(in: .whitespaces))
        if out.hasSuffix("/") { out.removeLast() }
        guard let parsed = URL(string: out), let scheme = parsed.scheme?.lowercased(), let host = parsed.host?.lowercased() else {
            return out.lowercased()
        }
        var normalized = "\(scheme)://\(host)"
        if let port = parsed.port { normalized += ":\(port)" }
        normalized += parsed.path
        if let query = parsed.query, !query.isEmpty {
            normalized += "?\(query)"
        }
        return normalized
    }

    static func extractQuotes(_ text: String) -> [String] {
        var quotes: [String] = []
        var current: String?
        var closer: Character = "\""
        for ch in text {
            if let open = current {
                if ch == closer {
                    let trimmed = open.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { quotes.append(trimmed) }
                    current = nil
                } else if ch == "\n" {
                    current = nil // petik tak tertutup di akhir baris: abaikan
                } else {
                    current = open + String(ch)
                }
            } else if ch == "\"" || ch == "\u{201C}" {
                current = ""
                closer = ch == "\"" ? "\"" : "\u{201D}"
            }
        }
        return quotes
    }

    static func quoteValid(_ quote: String, in source: String) -> Bool {
        let needle = normalizeForQuote(quote)
        guard !needle.isEmpty else { return false }
        return normalizeForQuote(source).contains(needle)
    }

    static func normalizeForQuote(_ text: String) -> String {
        let straightened = text.replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
            .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{2013}", with: "-").replacingOccurrences(of: "\u{2014}", with: "-")
        return normalizeWhitespace(straightened.lowercased())
    }

    static func normalizeWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    // MARK: Placeholder

    static func unresolvedPlaceholders(in answer: String) -> [String] {
        var found = allMatches(pattern: "\\{\\{[^}]{1,60}\\}\\}", in: answer)
        for marker in ["TODO:", "FIXME:", "[isi di sini]", "Lorem ipsum"]
        where answer.contains(marker) {
            found.append(marker)
        }
        return Array(Set(found)).sorted()
    }

    // MARK: Util regex (tanpa dependensi)

    private static func occurrences(of needle: String, in text: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var count = 0
        var searchRange = text.startIndex..<text.endIndex
        while let range = text.range(of: needle, range: searchRange) {
            count += 1
            searchRange = range.upperBound..<text.endIndex
        }
        return count
    }

    private static func allMatches(pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, range: range).map {
            nsText.substring(with: $0.range)
        }
    }

    private static func firstCapture(pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression( pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, range: range), match.numberOfRanges > 1 else { return nil }
        let capture = match.range(at: 1)
        guard capture.location != NSNotFound else { return nil }
        return nsText.substring(with: capture)
    }
}
