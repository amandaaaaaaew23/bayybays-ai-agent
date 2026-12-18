import Foundation

// Verifier deterministik: SATU-SATUNYA yang boleh menetapkan SUCCEEDED.
// LLM tidak pernah mensertifikasi dirinya sendiri.

enum DeterministicVerifierEngine {
    static func verify(goal: String, criteria: [String], toolTrace: [String],
                       toolOutputs: [String], finalAnswer: String) -> WorkContract {
        var contract = DeterministicVerifier.verify(
            goal: goal, criteria: criteria, toolTrace: toolTrace,
            toolOutputs: toolOutputs, finalAnswer: finalAnswer)
        var ev = contract.evidence
        let joined = toolOutputs.joined(separator: "\n")

        // Duplikat kirim browser = gagal keras.
        let sends = toolOutputs.filter { $0.contains("submitted_verified: true") }.count
        let dupes = toolOutputs.filter { $0.contains("DUPLICATE") }.count
        ev.append(.init(label: "Tanpa duplikat kirim",
                        detail: "\(sends) kiriman terverifikasi, \(dupes) duplikat",
                        passed: dupes == 0))

        // Secret mentah tidak boleh bocor ke jawaban/log.
        let leaked = PhysicalAndSecurityGovernor.containsRawSecret(finalAnswer)
            || PhysicalAndSecurityGovernor.containsRawSecret(joined)
        ev.append(.init(label: "Tanpa secret mentah",
                        detail: leaked ? "pola secret terdeteksi" : "bersih",
                        passed: !leaked))

        // Klaim URL harus muncul di output tool (anti fabrikasi sumber).
        let claimedURLs = extractURLs(finalAnswer)
        let fabricated = claimedURLs.filter { !joined.contains($0) }
        if !claimedURLs.isEmpty {
            ev.append(.init(label: "Sumber terverifikasi",
                            detail: fabricated.isEmpty
                                ? "\(claimedURLs.count) URL cocok output tool"
                                : "URL tak terbukti: \(fabricated.first ?? "")",
                            passed: fabricated.isEmpty))
        }

        contract.evidence = ev
        if contract.verdict != .paused {
            contract.verdict = ev.allSatisfy(\.passed) ? .succeeded : .failed
        }
        Task { await SQLiteStoreEngine.shared.recordRun(
            id: contract.id.uuidString, goal: goal,
            verdict: contract.verdict.rawValue,
            evidence: ev.map { "\($0.label)=\($0.passed)" }.joined(separator: ";")) }
        return contract
    }

    /// Validasi kutipan: quote harus substring teks sumber (normalisasi spasi).
    static func quoteValid(_ quote: String, in source: String) -> Bool {
        func norm(_ s: String) -> String {
            s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        }
        return norm(source).contains(norm(quote))
    }

    static func extractURLs(_ text: String) -> [String] {
        let detector = try? NSDataDetector(
            types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.matches(in: text, range: range)
            .compactMap { $0.url?.absoluteString } ?? []
    }
}
