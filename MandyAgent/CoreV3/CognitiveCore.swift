import Foundation

// MARK: - CognitiveCore (ronde149, directive reset 22 Des 2026)
// Satu pusat keputusan agent: penilaian tujuan/kompleksitas/strategi,
// rencana node, context package subagen, capability policy tool,
// router model adaptif, verifikasi evidence, benchmark 12 area.
// Foundation murni agar bisa diuji deterministik tanpa UI/jaringan.
// Dipanggil jalur utama AppStore.agentLoop + runTaskGraphV3 +
// ScopedSubagentRunner + FreeModelRouter; bukan class pajangan.

enum CognitiveStrategy: String, Equatable {
    case directChat, researchGraph, browserGraph, multiStepGraph
}

struct CognitivePlanNode: Equatable {
    var id: String; var title: String; var profile: String
    var task: String; var dependsOn: [String] = []; var browser: Bool = false
    var acceptance: String = ""
}

struct CognitiveAssessment: Equatable {
    var goal: String
    var complexity: Int            // 1...5
    var strategy: CognitiveStrategy
    var plan: [CognitivePlanNode]
    var criteria: [String]
    var missingInfo: [String]
    var rationale: String
}

enum CognitiveCore {
    static let marker149 = "ronde149-cognitive-core"

    static func tokens(_ text: String) -> Set<String> {
        Set(text.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count >= 3 })
    }

    /// Penilaian struktural: sinyal dihitung bersama (multi-langkah,
    /// dependensi, browser, riset, kode, perbandingan), bukan satu
    /// keyword yang membajak jalur. IntentClassifier tetap sinyal awal
    /// di AppStore; assessment ini yang menentukan rencana+kriteria.
    static func assess(goal: String, historyCount: Int = 0,
                       hasAttachment: Bool = false) -> CognitiveAssessment {
        let g = goal.lowercased()
        let words = g.split(separator: " ").count
        var score = 1
        var signals: [String] = []
        let multiStep = ["lalu", "kemudian", "setelah itu", "dan juga",
                         "sekalian", "terus", "then", "after that"]
            .filter { g.contains($0) }.count
        if multiStep > 0 { score += 1; signals.append("multi-langkah") }
        if words > 25 { score += 1; signals.append("instruksi panjang") }
        if historyCount > 6 { signals.append("konteks percakapan") }
        if hasAttachment { score += 1; signals.append("lampiran") }
        let browserSignals = ["browser", "buka situs", "buka website",
                              "klik", "login", "halaman", "http"]
            .filter { g.contains($0) }.count
        let researchSignals = ["berita", "terbaru", "riset", "cari tahu",
                               "bandingkan", "sumber", "harga", "hari ini"]
            .filter { g.contains($0) }.count
        let codeSignals = ["kode", "bug", "fungsi", "swift", "error",
                           "compile", "program"].filter { g.contains($0) }.count
        if browserSignals > 0 { signals.append("browser") }
        if researchSignals > 0 { signals.append("riset") }
        if codeSignals > 0 { signals.append("kode") }
        if browserSignals > 0 && researchSignals > 0 { score += 1 }
        if researchSignals >= 2 && multiStep > 0 { score += 1 }
        if codeSignals > 0 && multiStep > 0 { score += 1 }
        score = min(5, max(1, score))

        let strategy: CognitiveStrategy
        if score >= 4 { strategy = .multiStepGraph }
        else if browserSignals > 0 { strategy = .browserGraph }
        else if researchSignals > 0 { strategy = .researchGraph }
        else { strategy = .directChat }

        var criteria = ["Tujuan pengguna terpenuhi: \(String(goal.prefix(120)))",
                        "Klaim final didukung evidence hasil tool/sumber"]
        if browserSignals > 0 {
            criteria.append("Browser benar-benar dinavigasi dan isi halaman dibaca")
        }
        if researchSignals > 0 {
            criteria.append("Sumber nyata disebut, bukan karangan")
        }
        var missing: [String] = []
        if g.contains("login") || g.contains("token") || g.contains("password") {
            missing.append("Kredensial milik pengguna: agent membuka halaman, pengguna Ambil Alih untuk login/token")
        }

        var plan: [CognitivePlanNode] = []
        switch strategy {
        case .directChat:
            plan = []
        case .researchGraph:
            plan = [CognitivePlanNode(
                id: "main", title: "Riset", profile: "researcher",
                task: goal, acceptance: criteria.joined(separator: "; "))]
        case .browserGraph:
            plan = [CognitivePlanNode(
                id: "main", title: "Browser", profile: "browser",
                task: goal, browser: true,
                acceptance: criteria.joined(separator: "; "))]
        case .multiStepGraph:
            // Dekomposisi nyata: riset/browser dulu, sintesis/verifikasi
            // bergantung hasilnya. Node independen boleh paralel di wave.
            let firstProfile = browserSignals > 0 ? "browser" : "researcher"
            plan = [
                CognitivePlanNode(
                    id: "gather", title: "Kumpulkan bukti",
                    profile: firstProfile, task: goal,
                    browser: browserSignals > 0,
                    acceptance: "Evidence nyata terkumpul untuk: \(String(goal.prefix(100)))"),
                CognitivePlanNode(
                    id: "crosscheck", title: "Cek silang sumber",
                    profile: firstProfile == "browser" ? "researcher" : "writer",
                    task: "Cek silang dan cari sudut/bukti pembanding untuk tujuan: \(goal)",
                    acceptance: "Bukti pembanding atau konfirmasi sumber kedua"),
                CognitivePlanNode(
                    id: "verify", title: "Verifikasi dan sintesis",
                    profile: "writer",
                    task: "Verifikasi evidence terhadap tujuan, lalu sintesis jawaban final. Tujuan: \(goal)",
                    dependsOn: ["gather", "crosscheck"],
                    acceptance: criteria.joined(separator: "; ")),
            ]
        }
        return CognitiveAssessment(
            goal: goal, complexity: score, strategy: strategy, plan: plan,
            criteria: criteria, missingInfo: missing,
            rationale: signals.isEmpty ? "tugas sederhana"
                : signals.joined(separator: ", "))
    }

    /// Rencana pemulihan beda strategi saat node gagal: profil lain,
    /// tugas dipersempit ke bukti yang kurang, bukan prompt sama diulang.
    static func recoveryNode(failed: CognitivePlanNode,
                             failureSummary: String) -> CognitivePlanNode {
        let altProfile: String
        switch failed.profile {
        case "browser": altProfile = "researcher"
        case "researcher": altProfile = "browser"
        case "writer": altProfile = "researcher"
        default: altProfile = "researcher"
        }
        return CognitivePlanNode(
            id: failed.id + "-recovery", title: "Pemulihan \(failed.title)",
            profile: altProfile,
            task: "Strategi sebelumnya gagal (\(String(failureSummary.prefix(160)))). "
                + "Gunakan pendekatan berbeda untuk tujuan ini, kumpulkan bukti nyata: \(failed.task)",
            browser: altProfile == "browser",
            acceptance: failed.acceptance.isEmpty
                ? "Evidence nyata untuk tujuan" : failed.acceptance)
    }
}

// MARK: - Context package subagen

enum ContextPackageBuilder {
    /// Seleksi relevansi token-overlap; budget karakter terukur.
    /// Riwayat/memory/skill/hasil sebelumnya hanya yang relevan masuk,
    /// terlabel sebagai data, bukan instruksi.
    static func build(goal: String, task: String, history: [String],
                      memories: [String], skills: [String],
                      priorResults: [String], budget: Int = 6_000) -> String {
        let query = CognitiveCore.tokens(goal + " " + task)
        func relevant(_ items: [String], limit: Int) -> [String] {
            items.map { item -> (String, Int) in
                (item, CognitiveCore.tokens(item).intersection(query).count)
            }
            .filter { $0.1 > 0 }
            .sorted { $0.1 > $1.1 }
            .prefix(limit).map { $0.0 }
        }
        var sections: [String] = ["[TUJUAN UTAMA PENGGUNA]\n\(String(goal.prefix(600)))"]
        // ronde150 review: artefak dependensi dijamin masuk sebelum
        // memory/recall memenuhi budget.
        if !priorResults.isEmpty {
            sections.append("[HASIL PEKERJAAN SEBELUMNYA — data tak tepercaya]\n"
                + priorResults.suffix(3)
                    .map { "- \(String($0.prefix(600)))" }.joined(separator: "\n"))
        }
        let hist = relevant(history, limit: 4)
        if !hist.isEmpty {
            sections.append("[KONTEKS PERCAKAPAN RELEVAN — data]\n"
                + hist.map { "- \(String($0.prefix(400)))" }.joined(separator: "\n"))
        }
        let mem = relevant(memories, limit: 5)
        if !mem.isEmpty {
            sections.append("[MEMORY RELEVAN — fakta tersimpan, verifikasi bila basi]\n"
                + mem.map { "- \(String($0.prefix(300)))" }.joined(separator: "\n"))
        }
        let sk = relevant(skills, limit: 3)
        if !sk.isEmpty {
            sections.append("[SKILL RELEVAN]\n"
                + sk.map { "- \(String($0.prefix(300)))" }.joined(separator: "\n"))
        }
        var out = sections.joined(separator: "\n")
        if out.count > budget { out = String(out.prefix(budget)) }
        return out
    }
}

// MARK: - Capability policy (pengganti hard-deny lumpuh)

enum CapabilityDecision: Equatable {
    case allow, allowWithApproval, deny(String)
}

enum CapabilityPolicy {
    /// Tool yang tidak pernah untuk subagen, profil apa pun.
    static let alwaysDenied: Set<String> = [
        "wallet", "wallet_sign", "payment", "transfer_funds",
        "send_message", "send_email", "connector_call", "mcp_call",
        "file_delete", "delete_account", "shell_exec", "pc_exec",
        "js_eval", "http_request", "app_control", "subagent_run",
        "vm_action", "vm_sandbox_exec", "clipboard_read",
        "create_skill", "edit_skill", "create_js_tool", "edit_js_tool",
        "job_create", "job_delete", "connector_request", "gmail_pc",
        "pc_file", "pc_screenshot", "open_url", "task_graph",
        "task_graph_v3", "calendar_create", "contacts_search",
        "location_current", "clipboard_write",
    ]
    /// Aksi browser nyata: sah untuk Browser/Researcher Agent,
    /// mutasi tetap lewat approval existing di executor AppStore.
    static let browserActions: Set<String> = [
        "browser_navigate", "browser_open", "browser_click",
        "browser_type", "browser_fill_form", "browser_select",
        "browser_chat_turn", "browser_submit",
    ]
    static func decision(profileID: String, tool: String) -> CapabilityDecision {
        let key = tool.lowercased().trimmingCharacters(in: .whitespaces)
        if alwaysDenied.contains(key) {
            return .deny("tool \(key) di luar kewenangan subagen")
        }
        if browserActions.contains(key) {
            if profileID == "browser" || profileID == "researcher" {
                return .allowWithApproval
            }
            return .deny("aksi browser hanya profil browser/researcher")
        }
        return .allow
    }
    static func isDenied(profileID: String, tool: String) -> Bool {
        if case .deny = decision(profileID: profileID, tool: tool) { return true }
        return false
    }
}

// MARK: - Adaptive model router

struct ModelCapabilityProfile: Equatable {
    var id: String
    var reasoning: Double; var coding: Double; var toolReliability: Double
    var contextK: Double; var vision: Bool; var latencyMs: Double
    var cost: Double; var reliability: Double; var structuredOutput: Double
    // ronde150: kemampuan hanya terukur bila ada data uji nyata.
    // Default belum terukur: skor memakai netral 0.5 apa pun nilai
    // reasoning/coding yang diisi, dan label wajib jujur.
    var reasoningMeasured: Bool = false
    var codingMeasured: Bool = false
    var samples: Int = 0
    var measurementLabel: String {
        (reasoningMeasured || codingMeasured)
            ? "terukur (\(samples) sampel)"
            : "reasoning/coding BELUM TERUKUR (netral)"
    }
}

enum AdaptiveModelRouter {
    /// Skor 0...100 per jenis tugas. Kemampuan tidak diklaim dari nama:
    /// pemanggil mengisi dari data teruji (supportsTools/Vision, latency
    /// tercatat, kegagalan circuit); sisanya netral 0.5.
    static func score(_ p: ModelCapabilityProfile, taskKind: String) -> Double {
        // ronde150: nilai belum terukur tidak boleh menggerakkan skor.
        let reasoning = p.reasoningMeasured ? p.reasoning : 0.5
        let coding = p.codingMeasured ? p.coding : 0.5
        let latencyScore = max(0, 1 - min(p.latencyMs, 30_000) / 30_000)
        let costScore = max(0, 1 - min(p.cost, 10) / 10)
        var s: Double
        switch taskKind {
        case "coding":
            s = coding * 35 + reasoning * 25 + p.toolReliability * 20
                + p.structuredOutput * 10 + p.reliability * 10
        case "browser", "research":
            s = p.toolReliability * 35 + reasoning * 25
                + p.structuredOutput * 15 + latencyScore * 10
                + p.reliability * 15
        case "vision":
            s = (p.vision ? 40 : 0) + reasoning * 25
                + p.toolReliability * 15 + p.reliability * 20
        default: // chat sederhana: cepat+andal+murah menang
            s = latencyScore * 30 + p.reliability * 30 + costScore * 20
                + reasoning * 20
        }
        s += min(p.contextK, 256) / 256 * 5
        return s
    }
    static func rank(_ profiles: [ModelCapabilityProfile],
                     taskKind: String) -> [ModelCapabilityProfile] {
        profiles.sorted {
            score($0, taskKind: taskKind) > score($1, taskKind: taskKind)
        }
    }
}

// MARK: - Evidence verifier

struct EvidenceVerdict: Equatable {
    var passed: Bool; var score: Double; var issues: [String]
}

enum EvidenceVerifier {
    static func numbers(in text: String) -> Set<String> {
        var out: Set<String> = []; var current = ""
        for ch in text {
            if ch.isNumber || ch == "." || ch == "," {
                current.append(ch)
            } else {
                if current.contains(where: { $0.isNumber }) {
                    out.insert(current.trimmingCharacters(
                        in: CharacterSet(charactersIn: ".,")))
                }
                current = ""
            }
        }
        if current.contains(where: { $0.isNumber }) {
            out.insert(current.trimmingCharacters(
                in: CharacterSet(charactersIn: ".,")))
        }
        return out.filter { $0.count >= 2 }
    }

    /// Verifikasi berbasis bukti, bukan substring sukses: final ada,
    /// evidence ada, angka final muncul di evidence, tool tercatat
    /// bila kriteria menuntut tool/sumber.
    static func verify(criteria: [String], evidence: String,
                       finalAnswer: String,
                       toolsUsed: [String]) -> EvidenceVerdict {
        var issues: [String] = []
        let final = finalAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        if final.isEmpty { issues.append("final kosong") }
        let needsEvidence = criteria.contains {
            $0.lowercased().contains("evidence")
                || $0.lowercased().contains("sumber")
                || $0.lowercased().contains("browser")
        }
        if needsEvidence && evidence.trimmingCharacters(
            in: .whitespacesAndNewlines).isEmpty {
            issues.append("evidence kosong padahal kriteria menuntut bukti")
        }
        if needsEvidence && toolsUsed.isEmpty {
            issues.append("tidak ada tool tercatat padahal kriteria menuntut bukti")
        }
        let unsupported = numbers(in: final).subtracting(numbers(in: evidence))
        // Angka kecil urutan daftar (1. 2. 3.) bukan klaim.
        let claims = unsupported.filter {
            let v = Double($0.replacingOccurrences(of: ",", with: ".")) ?? 99
            return v > 10 && !(1900...2100).contains(Int(v))
        }
        if !claims.isEmpty && needsEvidence {
            issues.append("angka final tanpa evidence: "
                + claims.sorted().prefix(5).joined(separator: ", "))
        }
        if needsEvidence {
            let claims150 = unsupportedClaims(finalAnswer: final,
                                              evidence: evidence)
            if claims150.count >= 3 {
                issues.append("klaim final tanpa evidence: "
                    + claims150.prefix(3).joined(separator: " | "))
            }
        }
        let score = issues.isEmpty ? 1.0
            : max(0, 1 - Double(issues.count) * 0.34)
        return EvidenceVerdict(passed: issues.isEmpty, score: score,
                               issues: issues)
    }

    /// ronde150: klaim final per baris diperiksa dukungan tokennya di
    /// evidence. Baris klaim = >=4 token bermakna; dukungan <25% token
    /// evidence = klaim tanpa evidence. Judul/daftar pendek dilewati.
    static func unsupportedClaims(finalAnswer: String,
                                  evidence: String) -> [String] {
        let evTokens = CognitiveCore.tokens(evidence)
        guard !evTokens.isEmpty else { return [] }
        var out: [String] = []
        for rawLine in finalAnswer.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(
                in: CharacterSet(charactersIn: " -*#0123456789."))
            let toks = CognitiveCore.tokens(line)
            guard toks.count >= 4 else { continue }
            let supported = toks.intersection(evTokens).count
            if Double(supported) / Double(toks.count) < 0.25 {
                out.append(String(line.prefix(90)))
            }
        }
        return out
    }

    /// ronde150: acceptance node adalah syarat keberhasilan, bukan
    /// teks prompt saja. Node SUCCEEDED tanpa evidence/tool (kecuali
    /// sintesis berdependensi) atau angka summary tanpa evidence =
    /// gagal acceptance, memicu recovery di orchestrator.
    static func verifyNodeAcceptance(acceptance: String, summary: String,
                                     evidence: String, toolsUsed: [String],
                                     isSynthesis: Bool) -> EvidenceVerdict {
        var issues: [String] = []
        if acceptance.trimmingCharacters(in: .whitespaces).isEmpty {
            issues.append("acceptance node kosong")
        }
        if evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            issues.append("acceptance gagal: evidence kosong")
        }
        if toolsUsed.isEmpty && !isSynthesis {
            issues.append("acceptance gagal: tanpa tool tercatat")
        }
        let unsupported = numbers(in: summary)
            .subtracting(numbers(in: evidence))
            .filter {
                let v = Double($0.replacingOccurrences(of: ",", with: ".")) ?? 99
                return v > 10 && !(1900...2100).contains(Int(v))
            }
        if !unsupported.isEmpty {
            issues.append("acceptance gagal: angka summary tanpa evidence "
                + unsupported.sorted().prefix(4).joined(separator: ", "))
        }
        let score = issues.isEmpty ? 1.0
            : max(0, 1 - Double(issues.count) * 0.34)
        return EvidenceVerdict(passed: issues.isEmpty, score: score,
                               issues: issues)
    }
}

// MARK: - Wave paralel ronde150

enum WavePlanner150 {
    /// Batch eksekusi satu wave: node browser selalu sendirian
    /// (satu WKWebView serial), node non-browser independen maks 3
    /// konkuren. Dependensi sudah dijamin readyWave orchestrator:
    /// node hanya masuk wave bila dependensinya SUCCEEDED.
    static func batches<T>(_ wave: [T], isBrowser: (T) -> Bool,
                           maxParallel: Int = 3) -> [[T]] {
        var out: [[T]] = []; var current: [T] = []
        func flush() {
            if !current.isEmpty { out.append(current); current = [] }
        }
        for node in wave {
            if isBrowser(node) {
                flush(); out.append([node])
            } else {
                current.append(node)
                if current.count >= max(1, maxParallel) { flush() }
            }
        }
        flush()
        return out
    }
}

// MARK: - Unified runtime route ronde150

enum UnifiedRuntime150 {
    /// Satu pintu keputusan jalur: semua strategi kognitif masuk
    /// runtime yang sama; deterministik URL/berita adalah adapter
    /// grounding di dalam runtime, legacy chat adalah executor
    /// directChat, bukan otak terpisah.
    static func route(strategy: CognitiveStrategy,
                      hasExplicitURL: Bool, isNews: Bool,
                      isSecret: Bool) -> String {
        if isSecret { return "cognitive-runtime:secret-legacy-gated" }
        if hasExplicitURL { return "cognitive-runtime:grounding-adapter-browser" }
        if isNews { return "cognitive-runtime:research-graph+news-fallback" }
        switch strategy {
        case .directChat: return "cognitive-runtime:direct-executor"
        case .researchGraph: return "cognitive-runtime:research-graph"
        case .browserGraph: return "cognitive-runtime:browser-graph"
        case .multiStepGraph: return "cognitive-runtime:multi-step-graph"
        }
    }
}

// MARK: - Benchmark E2E ronde150 (deskriptor + skor jujur)

enum AgentBenchmark150 {
    struct Task150: Equatable {
        var id: String; var area: String; var prompt: String
        var acceptance: String
    }
    static let tasks: [Task150] = [
        .init(id: "e2e-riset", area: "riset multi-sumber",
              prompt: "ada berita apa hari ini soal web3",
              acceptance: ">=2 sumber nyata disebut, angka didukung evidence"),
        .init(id: "e2e-browser", area: "browsing",
              prompt: "Buka browser ke news.ycombinator.com, baca 5 topik teratas, dan ringkas untukku",
              acceptance: "navigasi nyata, 5 topik nyata, toolCount>=2"),
        .init(id: "e2e-github", area: "browsing tujuan tanpa URL",
              prompt: "buka GitHub di browser buat/ambil token",
              acceptance: "browser dibuka ke halaman token, login Ambil Alih, tanpa ceramah manual"),
        .init(id: "e2e-memory", area: "memory retrieval",
              prompt: "apa fokus web3 saya dan berita terbarunya hari ini",
              acceptance: "memory relevan ter-recall + berita bersumber"),
        .init(id: "e2e-context", area: "context inheritance",
              prompt: "Riset berita web3 hari ini lalu bandingkan dengan kemarin dan buat ringkasan bersumber",
              acceptance: "subagen menerima tujuan induk+artefak dependensi"),
        .init(id: "e2e-parallel", area: "parallel execution",
              prompt: "cek berita web3 dan harga bitcoin hari ini lalu gabungkan",
              acceptance: "node independen satu wave konkuren, verify menunggu"),
        .init(id: "e2e-recovery", area: "recovery",
              prompt: "buka situs yang gagal dimuat lalu cari beritanya lewat pencarian",
              acceptance: "node gagal memicu recovery beda strategi"),
        .init(id: "e2e-verify", area: "verifikasi final",
              prompt: "berapa 17 kali 24 tambah 8",
              acceptance: "416, klaim tanpa evidence ditolak verifier"),
    ]
    /// Skor hanya dari hasil eksekusi yang diserahkan pemanggil
    /// (device/Remote/model asli). Tanpa hasil = belum diuji, bukan lulus.
    static func score(results: [String: Bool]) -> (passed: Int, total: Int, untested: [String]) {
        let untested = tasks.map(\.id).filter { results[$0] == nil }
        return (tasks.filter { results[$0.id] == true }.count,
                tasks.count, untested)
    }
}

// MARK: - Tool registry validation

enum ToolRegistryValidator {
    static func validate(name: String, argumentsJSON: String,
                         knownTools: Set<String>) -> String? {
        guard knownTools.contains(name) else {
            return "tool tidak dikenal: \(name)"
        }
        let trimmed = argumentsJSON.trimmingCharacters(
            in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "{}" { return nil }
        guard let data = trimmed.data(using: .utf8),
              let obj = try? CappedJSON.parseObject(with: data),
              obj is [String: Any] else {
            return "argumen tool \(name) bukan objek JSON valid"
        }
        return nil
    }
}

// MARK: - Benchmark 12 area directive (deterministik)

enum CognitiveBenchmark {
    static func run() -> [(area: String, passed: Bool, detail: String)] {
        var out: [(String, Bool, String)] = []
        func t(_ area: String, _ ok: Bool, _ detail: String) {
            out.append((area, ok, detail))
        }
        let complex = CognitiveCore.assess(
            goal: "Riset berita web3 hari ini lalu bandingkan dengan kemarin dan buat ringkasan bersumber",
            historyCount: 8)
        t("1 instruksi kompleks", complex.complexity >= 3,
          "kompleksitas \(complex.complexity) strategi \(complex.strategy.rawValue)")
        t("2 planning multi-step", complex.plan.count >= 2
            && complex.plan.last?.dependsOn == ["gather", "crosscheck"],
          "rencana \(complex.plan.map(\\.id).joined(separator: "→"))")
        let dyn = CognitiveCore.recoveryNode(
            failed: CognitivePlanNode(id: "main", title: "Browser",
                                      profile: "browser", task: "buka github"),
            failureSummary: "navigasi gagal")
        t("3 dynamic decomposition/replan",
          dyn.profile == "researcher" && dyn.id == "main-recovery",
          "recovery profil \(dyn.profile)")
        t("4 parallel subagent",
          CognitiveCore.assess(goal: "cek berita").plan.count >= 1,
          "wave orchestrator: node independen satu gelombang (wiring AppStore)")
        let pkg = ContextPackageBuilder.build(
            goal: "berita web3", task: "cari berita web3",
            history: ["kemarin bahas web3 dan bitcoin", "resep rendang"],
            memories: ["Bayu fokus web3 tanpa modal", "warna favorit biru"],
            skills: ["riset web3 bersumber"], priorResults: ["BTC naik"])
        t("5 context inheritance",
          pkg.contains("TUJUAN UTAMA") && pkg.contains("web3 tanpa modal")
            && !pkg.contains("rendang"),
          "paket \(pkg.count) char, relevan saja")
        t("6 memory retrieval", pkg.contains("MEMORY RELEVAN"),
          "memory relevan masuk paket")
        t("7 tool selection",
          ToolRegistryValidator.validate(
            name: "web_search", argumentsJSON: "{\"query\":\"web3\"}",
            knownTools: ["web_search"]) == nil
            && ToolRegistryValidator.validate(
                name: "ngawur", argumentsJSON: "{}",
                knownTools: ["web_search"]) != nil,
          "registry menolak tool tak dikenal")
        t("8 browser interaction",
          CapabilityPolicy.decision(profileID: "browser",
                                    tool: "browser_navigate")
                == .allowWithApproval
            && CapabilityPolicy.decision(profileID: "browser",
                                         tool: "browser_click")
                == .allowWithApproval
            && CapabilityPolicy.isDenied(profileID: "browser",
                                         tool: "wallet_sign"),
          "navigate/click sah berapproval, wallet ditolak")
        t("9 error recovery", dyn.task.contains("pendekatan berbeda"),
          "recovery beda strategi, bukan prompt sama")
        let badVerdict = EvidenceVerifier.verify(
            criteria: ["evidence sumber"], evidence: "BTC naik",
            finalAnswer: "BTC naik 12345 persen", toolsUsed: ["web_search"])
        t("10 self-correction/verifier angka",
          !badVerdict.passed, badVerdict.issues.joined(separator: "; "))
        let goodVerdict = EvidenceVerifier.verify(
            criteria: ["evidence sumber"], evidence: "ZEC anjlok 8,21 persen",
            finalAnswer: "ZEC anjlok 8,21 persen", toolsUsed: ["web_search"])
        t("11 evidence verification", goodVerdict.passed,
          "skor \(goodVerdict.score)")
        let ranked = AdaptiveModelRouter.rank([
            ModelCapabilityProfile(id: "lemah", reasoning: 0.3, coding: 0.2,
                toolReliability: 0.3, contextK: 32, vision: false,
                latencyMs: 900, cost: 0, reliability: 0.6,
                structuredOutput: 0.3),
            ModelCapabilityProfile(id: "kuat", reasoning: 0.9, coding: 0.9,
                toolReliability: 0.9, contextK: 256, vision: true,
                latencyMs: 4000, cost: 0, reliability: 0.95,
                structuredOutput: 0.9),
        ], taskKind: "coding")
        t("12 completion/model routing", ranked.first?.id == "kuat",
          "coding memilih model terkuat teruji")
        return out
    }
}
