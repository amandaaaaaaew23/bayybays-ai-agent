import Foundation

/// Classifier intent deterministik pre-LLM. Urutan: benchmark > app_control
/// > browser > riset > chat. Prompt kontrol aplikasi tidak pernah ke researcher.
enum BaysIntent: Equatable {
    case benchmarkApex, benchmarkCore6
    case appControl(action: String, value: String)
    case browser, research, chat
}

enum IntentClassifier {
    enum BenchmarkDecision: Equatable {
        case none, negated, tool(String)
    }

    /// Pisah klausa agar negasi tidak bocor lintas klausa:
    /// "jangan buka browser, jalankan benchmark core6" tetap eksekusi.
    static func clauses(_ text: String) -> [String] {
        var parts = [text.lowercased()]
        for sep in [",", ";", ".", " tapi ", " melainkan ", " lalu "] {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func tokens(_ clause: String) -> [String] {
        clause.replacingOccurrences(of: "jangan-jangan", with: "mungkin")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    /// Negasi word-boundary dalam klausa yang sama, jendela maks 4 token
    /// sebelum kata eksekusi/target ("nonstop" bukan "stop").
    static func isNegated(clause: String, anchors: [String]) -> Bool {
        let toks = tokens(clause)
        var negations: [Int] = []
        for (i, tok) in toks.enumerated() {
            if ["jangan", "batalkan", "stop"].contains(tok) { negations.append(i) }
            if ["tidak", "nggak", "ngga", "gak", "enggak"].contains(tok),
               i + 1 < toks.count, ["usah", "perlu"].contains(toks[i + 1]) {
                negations.append(i)
            }
        }
        guard !negations.isEmpty else { return false }
        let anchorIdx = toks.indices.filter { anchors.contains(toks[$0]) }
        for neg in negations {
            for anchor in anchorIdx {
                if neg < anchor && anchor - neg <= 4 { return true }
                // "benchmark core6 jangan dijalankan": negasi setelah
                // target, sebelum kata kerja pasif.
                if neg > anchor && neg - anchor <= 3,
                   toks[neg...].contains(where: { ["dijalankan", "dilakukan", "dieksekusi"].contains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    static let executionTokens = ["jalankan", "run", "mulai", "eksekusi",
        "lakukan", "kerjakan", "tes", "test", "uji", "cek", "tolong",
        "ulangi", "rerun"]

    /// Keputusan benchmark per klausa. Benchmark generik = core6 nyata;
    /// Apex12 loopback hanya eksplisit. Riwayat ("cek skor kemarin")
    /// bukan eksekusi baru; "jalankan ulang ... terakhir" tetap eksekusi.
    static func benchmarkDecision(_ prompt: String) -> BenchmarkDecision {
        var sawNegated = false
        for clause in clauses(prompt) {
            let toks = tokens(clause)
            let hasTarget = toks.contains(where: {
                ["benchmark", "core6", "apex12", "apex"].contains($0)
            }) || clause.contains("core 6") || clause.contains("apex 12")
            guard hasTarget else { continue }
            let history = (toks.contains("hasil") || toks.contains("skor"))
                && toks.contains(where: { ["kemarin", "terakhir", "sebelumnya"].contains($0) })
                && !clause.contains("jalankan ulang") && !toks.contains("ulangi")
                && !toks.contains("rerun")
            if history { sawNegated = true; continue }
            let execution = toks.contains(where: { executionTokens.contains($0) })
                || clause.hasPrefix("benchmark") || clause.hasPrefix("apex")
                || clause.hasPrefix("core6") || clause.hasPrefix("core 6")
            guard execution else { continue }
            if isNegated(clause: clause,
                         anchors: executionTokens + ["benchmark", "core6", "apex12", "apex"]) {
                sawNegated = true; continue
            }
            if toks.contains("core6") || clause.contains("core 6") {
                return .tool("benchmark_core6")
            }
            if toks.contains("apex12") || clause.contains("apex 12")
                || (toks.contains("benchmark") && toks.contains("apex")) {
                return .tool("benchmark_apex12")
            }
            return .tool("benchmark_core6")
        }
        return sawNegated ? .negated : .none
    }

    // MARK: Steering / cancel-in-flight benchmark
    // Prompt stop/batalkan benchmark saat benchmark aktif = batalkan run
    // yang sedang jalan, bukan antre steering biasa dan bukan run baru.
    // Batal murni tidak diantrekan; batal + instruksi baru mengembalikan
    // sisa instruksi sebagai followUp untuk diantrekan tepat sekali.
    enum SteeringDecision: Equatable {
        case cancelBenchmark(followUp: String?)
        case steer
    }

    static let cancelVerbs = ["stop", "batalkan", "batalin", "hentikan",
        "berhenti", "cancel", "distop", "dibatalkan", "dihentikan"]
    static let benchmarkTargets = ["benchmark", "core6", "apex12", "apex"]
    static let steeringFiller = ["dulu", "sekarang", "aja", "saja", "ya",
        "dong", "please", "tolong", "deh", "nih"]

    static func isBenchmarkTarget(_ tok: String) -> Bool {
        benchmarkTargets.contains(tok)
            || (tok.hasSuffix("nya")
                && benchmarkTargets.contains(String(tok.dropLast(3))))
    }

    static func steeringClauses(_ prompt: String) -> [String] {
        clauses(prompt)
            .flatMap { $0.components(separatedBy: " dan ") }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func isCancelClause(_ clause: String) -> Bool {
        let toks = tokens(clause)
        // Pertanyaan ("kenapa benchmark berhenti") bukan perintah batal.
        if toks.contains(where: { ["kenapa", "mengapa", "bagaimana"].contains($0) }) {
            return false
        }
        let verbs = toks.indices.filter { cancelVerbs.contains(toks[$0]) }
        guard !verbs.isEmpty else { return false }
        // "jangan stop benchmark" / "nggak usah dibatalkan": negasi sebelum
        // kata batal berarti jangan membatalkan.
        for (i, tok) in toks.enumerated() {
            let negated = tok == "jangan"
                || (["tidak", "nggak", "ngga", "gak", "enggak"].contains(tok)
                    && i + 1 < toks.count
                    && ["usah", "perlu"].contains(toks[i + 1]))
            if negated && verbs.contains(where: { $0 > i && $0 - i <= 3 }) {
                return false
            }
        }
        return toks.contains(where: { isBenchmarkTarget($0) })
            || clause.contains("core 6") || clause.contains("apex 12")
    }

    /// Linguistik murni: ada klausa batal + target benchmark.
    static func isBenchmarkCancelPrompt(_ prompt: String) -> Bool {
        let trimmed = prompt.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let analytical = ["jelaskan", "apa ", "kenapa", "mengapa",
                          "bagaimana", "arti ", "maksud "]
            .contains { trimmed.hasPrefix($0) }
        guard !analytical else { return false }
        return steeringClauses(prompt).contains { isCancelClause($0) }
    }

    /// Keputusan untuk pesan yang masuk saat agent sedang jalan. Batal
    /// hanya bila benchmark benar-benar aktif; "stop" polos saat benchmark
    /// aktif = batal, selain itu steering biasa.
    static func steeringDecision(_ prompt: String,
                                 benchmarkActive: Bool) -> SteeringDecision {
        guard benchmarkActive else { return .steer }
        let allClauses = steeringClauses(prompt)
        func isBareCancelClause(_ clause: String) -> Bool {
            let toks = tokens(clause)
            return !toks.isEmpty
                && toks.contains(where: { cancelVerbs.contains($0) })
                && toks.allSatisfy {
                    cancelVerbs.contains($0) || steeringFiller.contains($0)
                }
        }
        let cancelClauses = allClauses.filter {
            isCancelClause($0) || isBareCancelClause($0)
        }
        guard !cancelClauses.isEmpty else { return .steer }
        let substantive = allClauses
            .filter { !cancelClauses.contains($0) }
            .filter { clause in
                tokens(clause).contains { !steeringFiller.contains($0) }
            }
        var followUp: String? = substantive.isEmpty
            ? nil : substantive.joined(separator: ", ")
        // Sisa yang hanya negasi benchmark bukan instruksi baru.
        if let text = followUp, benchmarkDecision(text) == .negated {
            followUp = nil
        }
        return .cancelBenchmark(followUp: followUp)
    }

    static func classify(_ prompt: String) -> BaysIntent {
        let trimmed = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let p = " " + trimmed + " "
        // Pertanyaan analitis tidak dibajak eksekusi deterministik.
        let analytical = ["jelaskan", "apa ", "kenapa", "mengapa", "bagaimana",
                          "arti ", "maksud "].contains { trimmed.hasPrefix($0) }
            && !trimmed.contains("jalankan")
        if !analytical {
            switch benchmarkDecision(prompt) {
            case .tool("benchmark_apex12"): return .benchmarkApex
            case .tool: return .benchmarkCore6
            case .negated, .none: break
            }
        }
        if analytical {
            return ["cari", "riset", "berita", "terbaru", "harga", "siapa", "apa itu"]
                .contains { p.contains($0) } ? .research : .chat
        }
        let controlVerbs = ["ganti", "ubah", "atur", "setel", "jadikan",
                            "pakai", "gunakan", "aktifkan", "matikan", "nyalakan"]
        for clause in clauses(prompt) {
            let toks = tokens(clause)
            guard toks.contains(where: { controlVerbs.contains($0) }),
                  !isNegated(clause: clause, anchors: controlVerbs) else { continue }
            if ["tema", "theme", "warna", "tampilan"].contains(where: { toks.contains($0) }) {
                return .appControl(action: "set_theme", value: prompt)
            }
            if toks.contains("model") || toks.contains("api") {
                return .appControl(action: "set_model", value: prompt)
            }
            if toks.contains("persona") || toks.contains("kepribadian") {
                return .appControl(action: "set_persona", value: prompt)
            }
            if toks.contains("navbar") || clause.contains("nav bar") || toks.contains("navigasi") {
                return .appControl(action: "set_navbar", value: prompt)
            }
        }
        for clause in clauses(prompt) {
            let toks = tokens(clause)
            if isNegated(clause: clause,
                         anchors: ["buka", "browser", "diskusi", "cari", "riset"]) { continue }
            if toks.contains("browser") || clause.contains("buka situs")
                || clause.contains("buka web")
                || (toks.contains("gemini") && toks.contains("diskusi"))
                // RONDE148_BROWSER_GOAL_GROUNDING: "buka GitHub"
                // tanpa URL/kata browser tetap tugas browser.
                || BrowserGoal148.resolve(prompt) != nil {
                return .browser
            }
            if ["cari", "riset", "berita", "terbaru", "harga", "siapa"]
                .contains(where: { toks.contains($0) }) || clause.contains("apa itu") {
                return .research
            }
        }
        return .chat
    }

    /// Jawaban final bersih manusia: JSON internal/trace/status tidak masuk
    /// chat. Jawaban biasa (termasuk contoh kode yang diminta user) utuh.
    static func cleanFinalAnswer(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let object = try? CappedJSON.parseObject(with: data) as? [String: Any] {
            for key in ["summary", "message", "answer", "result"] {
                if let value = object[key] as? String, !value.isEmpty {
                    return cleanFinalAnswer(value)
                }
            }
            // RONDE113_FINAL_EVIDENCE: JSON tanpa summary bukan
            // sukses generik; kosong agar gate final menolak jujur.
            return ""
        }
        let internalMarkers = ["SUCCEEDED", "[Subagent", "toolsUsed", "tool trace", "ΔE"]
        guard internalMarkers.contains(where: { raw.contains($0) }) else {
            return trimmed
        }
        var lines: [String] = []
        for line in raw.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            if t.hasPrefix("{") || t.hasPrefix("[Subagent") || t.hasPrefix("\"") { continue }
            if t.contains("SUCCEEDED") || t.contains("ΔE") || t.hasPrefix("graf ") { continue }
            if t.contains("tool trace") || t.contains("toolsUsed") { continue }
            lines.append(line)
        }
        let cleaned = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned
    }
}

// RONDE110_BROWSER_DETERMINISTIC: bukti device ronde107 —
// prompt "Buka browser ke news.ycombinator.com, baca 5 topik
// teratas, ringkas" >110 dtk tidak selesai dan browserOpenLog
// hanya webview_create/load_blank/did_finish_blank TANPA
// navigation_queued/scripts_install: model subagent tidak
// pernah memanggil browser_navigate (snapshot tab blank lalu
// berputar fallback model), lalu graf mencoba node kedua
// (2x deadline 90 dtk). Fix ronde106 (sintesis laporan) tidak
// kena akar karena tidak ada bukti tool konten sama sekali.
// Jalur ini deterministik: prompt berisi URL/domain eksplisit
// + kata kerja baca/buka/ringkas -> Swift menavigasi URL itu
// dulu, membaca DOM, menyintesis; model tidak ditunggu untuk
// memutuskan navigasi. Murni fungsi teks, dites emulator.
enum BrowserReadIntent110 {
    static let readVerbs: Set<String> = [
        "buka", "bukakan", "baca", "bacakan", "ringkas",
        "rangkum", "lihat", "cek", "ambil", "kunjungi",
        "open", "read", "summarize", "visit", "fetch",
    ]
    /// Ekstensi file yang bukan domain web.
    static let fileExtensions: Set<String> = [
        "swift", "py", "json", "md", "txt", "png", "jpg",
        "jpeg", "gif", "pdf", "ipa", "zip", "mp4", "mp3",
        "html", "htm", "css", "js", "ts", "log", "csv",
    ]

    /// RONDE114_NO_HIJACK: kata aksi browser di luar baca.
    /// Jalur deterministik hanya menavigasi + membaca; prompt
    /// "buka x.com lalu klik login/posting" yang dibajak jalur
    /// ini kehilangan tugas aksinya. Kata aksi sesudah
    /// soal/tentang/mengenai adalah topik bacaan, bukan perintah.
    static let actionVerbs114: Set<String> = [
        "klik", "login", "masuk", "posting", "post", "kirim",
        "isi", "daftar", "beli", "bayar", "unduh", "download",
        "hapus", "submit", "upload", "unggah", "simpan",
        "tulis", "ketik", "pilih", "centang",
    ]
    static func hasAction114(_ toks: [String]) -> Bool {
        for (i, tok) in toks.enumerated()
        where actionVerbs114.contains(tok) {
            let prev = toks[max(0, i - 2)..<i]
            if prev.contains(where: {
                ["soal", "tentang", "mengenai", "artikel"].contains($0)
            }) { continue }
            return true
        }
        return false
    }

    /// URL https ternormalisasi dari prompt, atau nil bila
    /// tidak ada domain eksplisit / tidak ada kata kerja baca /
    /// perintah dinegasikan / ada aksi di luar baca
    /// (RONDE114_NO_HIJACK). Email dan nama file ditolak.
    static func extractURL(_ prompt: String) -> String? {
        let toks = IntentClassifier.tokens(prompt)
        guard toks.contains(where: { readVerbs.contains($0) }),
              !hasAction114(toks)
        else { return nil }
        // "jangan buka browser ke x.com" bukan eksekusi.
        for clause in IntentClassifier.clauses(prompt) {
            if IntentClassifier.isNegated(
                clause: clause,
                anchors: Array(readVerbs) + ["browser"]) {
                return nil
            }
        }
        for rawToken in prompt.split(
            whereSeparator: { $0.isWhitespace }) {
            var token = String(rawToken).trimmingCharacters(
                in: CharacterSet(charactersIn: "\"'()[]{}<>"))
            // Buang tanda baca ekor kalimat, pertahankan path.
            while let last = token.last, ",;:!?".contains(last) {
                token.removeLast()
            }
            if token.hasSuffix(".") { token.removeLast() }
            let lower = token.lowercased()
            if lower.contains("@") { continue } // email
            var candidate = lower
            if candidate.hasPrefix("https://") {
                candidate = String(candidate.dropFirst(8))
            } else if candidate.hasPrefix("http://") {
                candidate = String(candidate.dropFirst(7))
            } else if candidate.contains("://") {
                continue // skema lain bukan jalur ini
            }
            let hostPart = candidate.split(
                separator: "/", maxSplits: 1).first.map(String.init)
                ?? candidate
            let labels = hostPart.split(separator: ".")
            guard labels.count >= 2,
                  let tld = labels.last,
                  tld.count >= 2,
                  tld.allSatisfy({ $0.isLetter }),
                  !fileExtensions.contains(String(tld)),
                  labels.allSatisfy({ label in
                      !label.isEmpty && label.allSatisfy {
                          $0.isLetter || $0.isNumber || $0 == "-"
                      }
                  })
            else { continue }
            return "https://" + candidate
        }
        return nil
    }

    /// Jumlah item yang diminta ("5 topik teratas"), cap 1...10.
    static func requestedCount(_ prompt: String) -> Int {
        let toks = IntentClassifier.tokens(prompt)
        for (i, tok) in toks.enumerated() {
            if let n = Int(tok), (1...10).contains(n),
               i + 1 < toks.count,
               ["topik", "berita", "judul", "item", "artikel",
                "postingan", "teratas"].contains(toks[i + 1]) {
                return n
            }
        }
        return 5
    }
}


// RONDE113_FINAL_EVIDENCE: prompt "ada berita apa hari ini
// soal web3" (screenshot device ronde110b) dijawab "Selesai."
// padahal subagen Riset sudah web_search/web_fetch dan node
// SUCCEEDED dengan evidence berita nyata; lapisan sintesis
// final membuang evidence. Intent berita/terkini tanpa URL
// kini deterministik: Swift web_search langsung + ringkas
// isi nyata; gagal = error jujur + sebab.
enum NewsIntent113 {
    static let newsTokens: Set<String> = [
        "berita", "news", "kabar", "headline", "headlines",
    ]
    static let freshTokens: Set<String> = [
        "terbaru", "terkini", "teranyar", "latest",
    ]
    static let filler: Set<String> = [
        "ada", "apa", "apakah", "berita", "news", "kabar",
        "headline", "headlines",
        "hari", "ini", "soal", "tentang", "mengenai", "terbaru",
        "terkini", "teranyar", "latest", "tolong", "cari",
        "carikan", "cek", "lihat", "ringkas", "rangkum",
        "kasih", "berikan", "info", "informasi", "update",
        "perkembangan", "yang", "di", "ke", "dari", "untuk",
        "dong", "ya", "please", "the", "a", "an", "of", "on",
        "today", "jangan", "tidak", "usah", "perlu",
        // RONDE114_NO_HIJACK: sisa frasa tanya Inggris + jumlah
        // ("what is the latest news about bitcoin", "5 berita
        // web3 teratas") tidak mengotori topik/query.
        "about", "regarding", "what", "is", "are", "show",
        "me", "give", "get", "teratas", "top", "sebanyak", "buat",
        // RONDE159 filler perintah jumlah: "berikan 3 berita
        // web3" topiknya web3, bukan "berikan web3".
        "berikan", "tampilkan", "kasihkan", "daftar", "list",
        "minta", "ingin", "mau", "butuh", "sajikan",
        "sebutkan", "judul", "item", "artikel", "postingan",
        "headline", "headlines", "satu", "dua", "tiga",
        "empat", "lima", "enam", "tujuh", "delapan",
        "sembilan", "sepuluh",
    ]
    /// RONDE114_NO_HIJACK: kata yang membuat prompt BUKAN
    /// sekadar minta daftar berita hari ini: kreatif/transformasi
    /// (buatkan/terjemahkan), analitis (kenapa/dampak/hoaks),
    /// atau aksi lanjutan (simpan/kirim/posting). Jalur
    /// deterministik yang membajaknya membuang tugas aslinya;
    /// prompt seperti ini ke graf riset. Kata sesudah
    /// soal/tentang/mengenai adalah topik ("berita simpan
    /// pinjam terbaru"), bukan perintah.
    static let hijackTokens114: Set<String> = [
        "buatkan", "tuliskan", "tulis", "terjemahkan",
        "translate", "write", "simpan", "kirimkan", "kirim",
        "posting", "analisis", "analisa", "bandingkan",
        "kenapa", "mengapa", "bagaimana", "dampak", "pengaruh",
        "hoaks", "hoax", "benarkah", "fakta",
    ]
    static func hijacked114(_ toks: [String]) -> Bool {
        for (i, tok) in toks.enumerated()
        where hijackTokens114.contains(tok) {
            let prev = toks[max(0, i - 2)..<i]
            if prev.contains(where: {
                ["soal", "tentang", "mengenai"].contains($0)
            }) { continue }
            return true
        }
        return false
    }
    /// Topik berita dari prompt, nil bila bukan intent berita/
    /// terkini, dinegasikan, atau pertanyaan definisi.
    static func topic(_ prompt: String) -> String? {
        let toks = IntentClassifier.tokens(prompt)
        let lower = prompt.lowercased()
        if lower.contains("apa itu") || lower.hasPrefix("jelaskan")
            || lower.hasPrefix("arti ") || lower.hasPrefix("maksud ") {
            return nil
        }
        for clause in IntentClassifier.clauses(prompt) {
            if IntentClassifier.isNegated(
                clause: clause,
                anchors: Array(newsTokens) + ["cari", "cek"]) {
                return nil
            }
        }
        // RONDE114_NO_HIJACK: kreatif/analitis/aksi lanjutan
        // bukan daftar berita; waktu lampau/depan bukan "hari
        // ini" (query deterministik akan salah tanggal); harga
        // tanpa kata berita adalah intent harga, bukan berita.
        if hijacked114(toks) { return nil }
        if toks.contains(where: {
            ["kemarin", "besok", "lusa"].contains($0)
        }) || lower.contains("minggu lalu")
            || lower.contains("bulan lalu")
            || lower.contains("tahun lalu") { return nil }
        let hasNews = toks.contains { newsTokens.contains($0) }
        if toks.contains("harga") && !hasNews { return nil }
        let hasFresh = toks.contains { freshTokens.contains($0) }
            || lower.contains("hari ini")
        guard hasNews || (hasFresh && toks.contains {
            ["soal", "tentang", "mengenai", "update",
             "perkembangan"].contains($0)
        }) else { return nil }
        let topicToks = toks.filter {
            !filler.contains($0) && Int($0) == nil
        }
        guard !topicToks.isEmpty else { return nil }
        return topicToks.prefix(6).joined(separator: " ")
    }
    static func query(_ topic: String) -> String {
        "berita \(topic) hari ini terbaru"
    }
}


// RONDE148_BROWSER_GOAL_GROUNDING: bukti device ronde143 —
// "buka GitHub di browser buat/ambil token" dijawab ceramah
// manual + karangan "tidak punya tool buka tab browser",
// padahal browser_navigate tersedia. Akar: tujuan browser
// tanpa URL lengkap diserahkan utuh ke model gratis untuk
// memutuskan navigasi pertama; model lemah tool-calling
// memilih teks. Pola agent browser terbukti (browser-use,
// Playwright MCP): observasi terstruktur dulu, aksi kecil
// terverifikasi, model bernalar di atas state nyata — bukan
// menebak dari nol. Di sini Swift me-resolve tujuan jadi URL
// awal (grounding), menavigasi + snapshot, baru model
// melanjutkan langkah berikutnya dari state itu. Resolver
// umum: URL eksplisit, nama layanan dikenal, atau pencarian
// web untuk nama tak dikenal; bukan tambalan satu situs.
enum BrowserGoal148 {
    struct Goal: Equatable {
        var url: String
        var label: String
        /// Login/token/password/OTP: agent membuka halamannya,
        /// langkah kredensialnya milik user (Ambil Alih).
        var needsTakeover: Bool
        /// Ada aksi di luar buka/baca (klik/isi/posting/dll).
        var actionBeyondRead: Bool
    }

    static let siteAliases148: [(tokens: [String], url: String, label: String)] = [
        (["github"], "https://github.com", "GitHub"),
        (["gitlab"], "https://gitlab.com", "GitLab"),
        (["youtube"], "https://www.youtube.com", "YouTube"),
        (["gmail"], "https://mail.google.com", "Gmail"),
        (["google", "drive"], "https://drive.google.com", "Google Drive"),
        (["google"], "https://www.google.com", "Google"),
        (["telegram"], "https://web.telegram.org", "Telegram"),
        (["whatsapp"], "https://web.whatsapp.com", "WhatsApp"),
        (["instagram"], "https://www.instagram.com", "Instagram"),
        (["twitter"], "https://x.com", "X"),
        (["facebook"], "https://www.facebook.com", "Facebook"),
        (["tiktok"], "https://www.tiktok.com", "TikTok"),
        (["linkedin"], "https://www.linkedin.com", "LinkedIn"),
        (["reddit"], "https://www.reddit.com", "Reddit"),
        (["wikipedia"], "https://id.wikipedia.org", "Wikipedia"),
        (["hacker", "news"], "https://news.ycombinator.com", "Hacker News"),
        (["gemini"], "https://gemini.google.com/app", "Gemini"),
        (["chatgpt"], "https://chatgpt.com", "ChatGPT"),
        (["tokopedia"], "https://www.tokopedia.com", "Tokopedia"),
        (["shopee"], "https://shopee.co.id", "Shopee"),
    ]

    static let openVerbs148: Set<String> = [
        "buka", "bukakan", "kunjungi", "masuk", "open", "visit",
        "lihat", "cek", "ambil", "buat", "login",
    ]
    static let takeoverTokens148: Set<String> = [
        "token", "password", "login", "otp", "captcha",
        "passkey", "kredensial", "credential",
    ]

    static func resolve(_ prompt: String) -> Goal? {
        let toks = IntentClassifier.tokens(prompt)
        guard toks.contains(where: { openVerbs148.contains($0) })
            || toks.contains("browser") else { return nil }
        for clause in IntentClassifier.clauses(prompt) {
            if IntentClassifier.isNegated(
                clause: clause,
                anchors: Array(openVerbs148) + ["browser"]) {
                return nil
            }
        }
        let needsTakeover = toks.contains {
            takeoverTokens148.contains($0) }
        let actionBeyond = BrowserReadIntent110.hasAction114(toks)
        // Nama layanan dikenal menang atas pencarian generik.
        for alias in siteAliases148
        where alias.tokens.allSatisfy({ toks.contains($0) }) {
            var url = alias.url
            // Tujuan token GitHub adalah halaman tokennya
            // sendiri, bukan beranda (user menyebut token).
            if alias.label == "GitHub" && toks.contains("token") {
                url = "https://github.com/settings/tokens"
            }
            return Goal(url: url, label: alias.label,
                        needsTakeover: needsTakeover,
                        actionBeyondRead: actionBeyond)
        }
        // "buka <nama> di browser" nama tak dikenal: cari web
        // dulu, jangan ceramah. Nama = token sesudah kata buka
        // yang bukan kata pengisi/browser.
        if toks.contains("browser"),
           let idx = toks.firstIndex(where: {
               ["buka", "bukakan", "kunjungi", "open"].contains($0) }) {
            let filler: Set<String> = ["di", "ke", "browser", "situs",
                "web", "halaman", "tolong", "dong", "ya", "the"]
            let name = toks.dropFirst(idx + 1)
                .prefix(3).filter { !filler.contains($0) }
            if let first = name.first, first.count >= 3 {
                let query = name.joined(separator: " ")
                let encoded = query.addingPercentEncoding(
                    withAllowedCharacters: .urlQueryAllowed) ?? query
                return Goal(
                    url: "https://duckduckgo.com/?q=\(encoded)",
                    label: "pencarian \(query)",
                    needsTakeover: needsTakeover,
                    actionBeyondRead: actionBeyond)
            }
        }
        return nil
    }
}
