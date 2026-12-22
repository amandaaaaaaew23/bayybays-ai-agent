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
    // ronde151: override tool node, mis. riset paralel tanpa
    // browser_*); nil = tool profil penuh (researcher tunggal
    // tetap browser penuh). Resource batching diturunkan dari
    // tool yang benar-benar ditawarkan, bukan nama profil.
    var toolOverride: [String]? = nil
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
        // ronde151: klausa independen "X dan Y lalu gabungkan"
        // adalah dekomposisi paralel nyata, bukan 1 node serial
        // (audit ronde150: prompt e2e-parallel skor 3, 1 node).
        let clauses151 = browserSignals == 0 && researchSignals > 0
            ? independentClauses151(goal) : []
        if clauses151.count >= 2 {
            score = max(score, 3); signals.append("klausa independen paralel")
        }
        score = min(5, max(1, score))

        let strategy: CognitiveStrategy
        if clauses151.count >= 2 || score >= 4 { strategy = .multiStepGraph }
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
            if clauses151.count >= 2 {
                // ronde151: tiap klausa node researcher paralel
                // TANPA browser_* (web_search/fetch konkuren),
                // verify writer menunggu semuanya.
                var nodes151 = clauses151.enumerated().map { idx, clause in
                    CognitivePlanNode(
                        id: "clause-\(idx + 1)", title: "Riset klausa \(idx + 1)",
                        profile: "researcher", task: clause,
                        acceptance: "Evidence nyata bersumber untuk: \(clause)",
                        toolOverride: ToolCapabilityRegistry151.parallelResearchTools)
                }
                nodes151.append(CognitivePlanNode(
                    id: "verify", title: "Gabungkan dan verifikasi",
                    profile: "writer",
                    task: "Gabungkan evidence semua klausa, verifikasi terhadap tujuan, lalu sintesis jawaban final. Tujuan: \(goal)",
                    dependsOn: clauses151.indices.map { "clause-\($0 + 1)" },
                    acceptance: criteria.joined(separator: "; ")))
                plan = nodes151
                break
            }
            // Dekomposisi nyata: riset/browser dulu, sintesis/verifikasi
            // bergantung hasilnya. Node independen boleh paralel di wave.
            let firstProfile = browserSignals > 0 ? "browser" : "researcher"
            // ronde151: gather+crosscheck researcher non-browser
            // ditawari tool paralel saja agar wave benar-benar
            // konkuren; node browser tetap serial resource browser.
            let parallel151: [String]? = firstProfile == "researcher"
                ? ToolCapabilityRegistry151.parallelResearchTools : nil
            plan = [
                CognitivePlanNode(
                    id: "gather", title: "Kumpulkan bukti",
                    profile: firstProfile, task: goal,
                    browser: browserSignals > 0,
                    acceptance: "Evidence nyata terkumpul untuk: \(String(goal.prefix(100)))",
                    toolOverride: parallel151),
                CognitivePlanNode(
                    id: "crosscheck", title: "Cek silang sumber",
                    profile: firstProfile == "browser" ? "researcher" : "writer",
                    task: "Cek silang dan cari sudut/bukti pembanding untuk tujuan: \(goal)",
                    acceptance: "Bukti pembanding atau konfirmasi sumber kedua",
                    toolOverride: parallel151),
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

    /// ronde151: pecah "X dan Y lalu gabungkan" jadi klausa
    /// independen. Konservatif: wajib penanda gabung di ekor,
    /// tiap klausa >=3 kata, tanpa kata dependensi di inti,
    /// maks 3 klausa. Selain itu [] (jalur lama utuh).
    static func independentClauses151(_ goal: String) -> [String] {
        let g = goal.lowercased()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let joinMarkers = ["lalu gabungkan", "kemudian gabungkan",
                           "dan gabungkan", "lalu satukan",
                           "kemudian satukan", "then combine",
                           "and combine"]
        guard let marker = joinMarkers.first(where: { g.contains($0) }),
              let range = g.range(of: marker) else { return [] }
        let core = String(g[..<range.lowerBound])
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,.;"))
        // Dependensi berurutan di inti bukan klausa independen.
        for dep in ["lalu", "kemudian", "setelah", "then", "after"] {
            if core.contains(" \(dep) ") { return [] }
        }
        let parts = core.components(separatedBy: " dan ")
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,.;")) }
            .filter { $0.split(separator: " ").count >= 3 }
        guard parts.count >= 2 else { return [] }
        return Array(parts.prefix(3))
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


// MARK: - Tool capability registry ronde151 (satu tabel)

/// Metadata tool satu sumber: resource (kunci serialisasi),
/// parallelSafe (boleh konkuren), egress (keluar perangkat),
/// subagentDenied, approval. CapabilityPolicy, hard-deny runner,
/// batching wave, dan validator eksekusi semua menurunkan dari
/// tabel ini (audit ronde150: daftar deny divergen, metadata
/// tidak ada). PORT konsep Hermes parallelSafe + DeepSeek
/// ToolPipeline batch exclusive, implementasi Swift native.
struct ToolCapability151: Equatable {
    var resource: String
    var parallelSafe: Bool
    var egress: Bool
    var subagentDenied: Bool
    var approval: Bool
}

enum ToolCapabilityRegistry151 {
    static let table: [String: ToolCapability151] = [
        "get_datetime": .init(resource: "local", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "app_knowledge": .init(resource: "local", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "app_control": .init(resource: "app", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "agent_plan": .init(resource: "local", parallelSafe: false, egress: false, subagentDenied: false, approval: false),
        "subagent_run": .init(resource: "orchestration", parallelSafe: false, egress: false, subagentDenied: true, approval: false),
        "task_graph": .init(resource: "orchestration", parallelSafe: false, egress: false, subagentDenied: true, approval: false),
        "task_graph_v3": .init(resource: "orchestration", parallelSafe: false, egress: false, subagentDenied: true, approval: false),
        "benchmark_apex12": .init(resource: "benchmark", parallelSafe: false, egress: false, subagentDenied: false, approval: false),
        "benchmark_core6": .init(resource: "benchmark", parallelSafe: false, egress: false, subagentDenied: false, approval: false),
        "calculator": .init(resource: "local", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "web_fetch": .init(resource: "web", parallelSafe: true, egress: true, subagentDenied: false, approval: false),
        "http_request": .init(resource: "web", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "memory": .init(resource: "memory", parallelSafe: false, egress: false, subagentDenied: false, approval: false),
        "file_list": .init(resource: "file", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "file_read": .init(resource: "file", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "file_write": .init(resource: "file", parallelSafe: false, egress: false, subagentDenied: false, approval: true),
        "clipboard_read": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "clipboard_write": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "open_url": .init(resource: "device", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "notify": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: false, approval: true),
        "device_info": .init(resource: "local", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "job_create": .init(resource: "job", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "job_list": .init(resource: "job", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "job_delete": .init(resource: "job", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "connector_request": .init(resource: "connector", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "mcp_call": .init(resource: "connector", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "web_search": .init(resource: "web", parallelSafe: true, egress: true, subagentDenied: false, approval: false),
        "browser_open": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_navigate": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_read_dom": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_click": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_type": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_snapshot": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_wait": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_find": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_select": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_fill_form": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_scroll": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_screenshot": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_chat_turn": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "browser_tabs": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "browser_submit": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: false, approval: true),
        "chat_turn": .init(resource: "browser", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "location_current": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "contacts_search": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "calendar_events": .init(resource: "device", parallelSafe: true, egress: false, subagentDenied: false, approval: false),
        "calendar_create": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "reminder_create": .init(resource: "device", parallelSafe: false, egress: false, subagentDenied: false, approval: true),
        "shell_exec": .init(resource: "sandbox", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "js_eval": .init(resource: "sandbox", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "pc_list": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "pc_status": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "pc_exec": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "pc_file": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "pc_screenshot": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "vm_list": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: false, approval: false),
        "vm_action": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "vm_sandbox_exec": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "gmail_pc": .init(resource: "pc", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "integration_task": .init(resource: "integration", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "wallet": .init(resource: "wallet", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "wallet_sign": .init(resource: "wallet", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "payment": .init(resource: "wallet", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "transfer_funds": .init(resource: "wallet", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "send_message": .init(resource: "egress", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "send_email": .init(resource: "egress", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "connector_call": .init(resource: "connector", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "file_delete": .init(resource: "file", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "delete_account": .init(resource: "app", parallelSafe: false, egress: true, subagentDenied: true, approval: true),
        "create_skill": .init(resource: "app", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "edit_skill": .init(resource: "app", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "create_js_tool": .init(resource: "app", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
        "edit_js_tool": .init(resource: "app", parallelSafe: false, egress: false, subagentDenied: true, approval: true),
    ]
    /// Tool tak dikenal: serial + approval + deny subagen
    /// (fail-closed), bukan paralel diam-diam.
    static let unknown = ToolCapability151(
        resource: "unknown", parallelSafe: false, egress: true,
        subagentDenied: true, approval: true)
    static func capability(for tool: String) -> ToolCapability151 {
        table[tool.lowercased().trimmingCharacters(in: .whitespaces)]
            ?? unknown
    }
    static func isKnown(_ tool: String) -> Bool {
        table[tool.lowercased().trimmingCharacters(in: .whitespaces)] != nil
    }
    static var subagentDeniedTools: Set<String> {
        Set(table.filter { $0.value.subagentDenied }.keys)
    }
    /// Tool riset yang aman konkuren untuk node paralel:
    /// tanpa browser_* (satu WKWebView serial).
    static let parallelResearchTools = ["web_search", "web_fetch",
                                        "get_datetime"]
    /// Resource node dari tool yang benar-benar ditawarkan:
    /// ada tool browser = "browser" (serial); semua parallelSafe
    /// = "parallel"; selain itu resource tool pertama yang
    /// tidak parallelSafe (serial per resource itu).
    static func nodeResource(offeredTools: [String]) -> String {
        if offeredTools.isEmpty { return "parallel" }
        let caps = offeredTools.map { capability(for: $0) }
        if caps.contains(where: { $0.resource == "browser" }) {
            return "browser"
        }
        if caps.allSatisfy(\.parallelSafe) { return "parallel" }
        return caps.first(where: { !$0.parallelSafe })?.resource
            ?? "parallel"
    }
}

enum CapabilityPolicy {
    /// Turunan registry ronde151 — bukan daftar terpisah.
    static var alwaysDenied: Set<String> {
        ToolCapabilityRegistry151.subagentDeniedTools
    }
    static var browserActions: Set<String> {
        Set(ToolCapabilityRegistry151.table
            .filter { $0.value.resource == "browser" && $0.value.approval }
            .keys)
    }
    static func decision(profileID: String, tool: String) -> CapabilityDecision {
        let key = tool.lowercased().trimmingCharacters(in: .whitespaces)
        let cap = ToolCapabilityRegistry151.capability(for: key)
        if cap.subagentDenied {
            return .deny("tool \(key) di luar kewenangan subagen")
        }
        if cap.resource == "browser" {
            if profileID == "browser" || profileID == "researcher" {
                return cap.approval ? .allowWithApproval : .allow
            }
            return .deny("resource browser hanya profil browser/researcher")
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
    // ronde151: toolReliability hanya terukur bila ada outcome
    // tool nyata tercatat; selain itu prior supportsTools dan
    // label wajib menyebut prior, bukan rate terukur.
    var toolMeasured: Bool = false
    var toolSamples: Int = 0
    var measurementLabel: String {
        let base = (reasoningMeasured || codingMeasured)
            ? "terukur (\(samples) sampel)"
            : "reasoning/coding BELUM TERUKUR (netral)"
        return base + (toolMeasured
            ? "; tool terukur (\(toolSamples) outcome)"
            : "; tool prior supportsTools BELUM TERUKUR")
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
        case "writing":
            s = reasoning * 30 + p.structuredOutput * 25
                + latencyScore * 15 + p.reliability * 20 + costScore * 10
        case "data":
            s = reasoning * 25 + p.toolReliability * 25
                + p.structuredOutput * 25 + p.reliability * 15
                + latencyScore * 10
        case "security":
            s = reasoning * 35 + p.structuredOutput * 20
                + p.reliability * 25 + p.toolReliability * 20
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
    /// ronde151: taskKind dari strategi kognitif / profil
    /// subagen, bukan hanya vision/research/chat.
    static func taskKind(strategy: CognitiveStrategy) -> String {
        switch strategy {
        case .directChat: return "chat"
        case .researchGraph: return "research"
        case .browserGraph: return "browser"
        case .multiStepGraph: return "research"
        }
    }
    static func taskKind(profileID: String) -> String {
        switch profileID {
        case "coder": return "coding"
        case "browser": return "browser"
        case "researcher": return "research"
        case "writer": return "writing"
        case "data": return "data"
        case "security": return "security"
        default: return "chat"
        }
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
    /// ronde151: normalisasi angka Indonesia ke kanonik.
    /// "1.234.567,89" -> "1234567.89", "8,21" -> "8.21",
    /// "1.234" (ribuan) -> "1234", "3.14" tetap "3.14".
    static func normalizeNumber151(_ raw: String) -> String? {
        var t = raw.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
        guard t.contains(where: { $0.isNumber }) else { return nil }
        if t.contains(",") {
            // Koma = desimal Indonesia; titik = pemisah ribuan.
            t = t.replacingOccurrences(of: ".", with: "")
                .replacingOccurrences(of: ",", with: ".")
        } else if t.contains(".") {
            let parts = t.split(separator: ".").map(String.init)
            let isThousands = parts.count >= 2
                && (1...3).contains(parts[0].count)
                && parts.dropFirst().allSatisfy { $0.count == 3 }
            if isThousands { t = parts.joined() }
        }
        guard let v = Double(t) else { return nil }
        if v == v.rounded() && abs(v) < 1e15 {
            return String(Int(v))
        }
        var out = String(v)
        while out.hasSuffix("0") { out.removeLast() }
        if out.hasSuffix(".") { out.removeLast() }
        return out
    }

    static func numbers(in text: String) -> Set<String> {
        var out: Set<String> = []; var current = ""
        func flush() {
            if let n = normalizeNumber151(current) { out.insert(n) }
            current = ""
        }
        for ch in text {
            if ch.isNumber || ch == "." || ch == "," {
                current.append(ch)
            } else { flush() }
        }
        flush()
        return out
    }

    /// ronde151: angka klaim final. Angka >10, berdesimal, atau
    /// kecil berunit (8 persen, 5 dolar) adalah klaim yang wajib
    /// didukung evidence — audit ronde150: angka <=10 lolos
    /// tanpa bukti. Penomoran daftar di awal baris bukan klaim.
    static func claimNumbers151(in text: String) -> Set<String> {
        let units: Set<String> = ["persen", "%", "dolar", "usd",
            "rupiah", "juta", "miliar", "ribu", "poin", "x",
            "btc", "eth", "token", "hari", "jam", "menit", "detik"]
        var out: Set<String> = []
        for rawLine in text.split(separator: "\n") {
            var line = String(rawLine)
            // Buang penomoran "1. " / "2) " di awal baris.
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let dot = trimmed.firstIndex(where: { $0 == "." || $0 == ")" }),
               trimmed[..<dot].allSatisfy({ $0.isNumber }),
               !trimmed[..<dot].isEmpty {
                line = String(trimmed[trimmed.index(after: dot)...])
            }
            let words = line.lowercased()
                .split(whereSeparator: { $0 == " " || $0 == "\t" })
                .map(String.init)
            for (i, word) in words.enumerated() {
                let cleaned = word.trimmingCharacters(
                    in: CharacterSet(charactersIn: ".,;:()[]\""))
                guard cleaned.contains(where: { $0.isNumber }),
                      cleaned.allSatisfy({ $0.isNumber || $0 == "." || $0 == "," || $0 == "%" })
                else { continue }
                let hasPercent = cleaned.hasSuffix("%")
                let numText = hasPercent ? String(cleaned.dropLast()) : cleaned
                guard let canon = normalizeNumber151(numText),
                      let v = Double(canon) else { continue }
                let next = i + 1 < words.count
                    ? words[i + 1].trimmingCharacters(
                        in: CharacterSet(charactersIn: ".,;:()[]\""))
                    : ""
                let isYear = (1900...2100).contains(Int(v)) && v == v.rounded()
                if isYear { continue }
                if v > 10 || canon.contains(".") || hasPercent
                    || units.contains(next) {
                    out.insert(canon)
                }
            }
        }
        return out
    }

    /// Verifikasi berbasis bukti, bukan substring sukses: final ada,
    /// evidence ada, angka final muncul di evidence, tool tercatat
    /// bila kriteria menuntut tool/sumber. Evidence yang diserahkan
    /// pemanggil wajib hanya node SUCCEEDED (ronde151).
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
        let claims = claimNumbers151(in: final)
            .subtracting(numbers(in: evidence))
        if !claims.isEmpty && needsEvidence {
            issues.append("angka final tanpa evidence: "
                + claims.sorted().prefix(5).joined(separator: ", "))
        }
        if needsEvidence {
            // ronde151: >=1 baris klaim tak didukung memicu isu
            // (sebelumnya >=3, klaim karangan tunggal lolos).
            let claims150 = unsupportedClaims(finalAnswer: final,
                                              evidence: evidence)
            if !claims150.isEmpty {
                issues.append("klaim final tanpa evidence: "
                    + claims150.prefix(3).joined(separator: " | "))
            }
        }
        let score = issues.isEmpty ? 1.0
            : max(0, 1 - Double(issues.count) * 0.34)
        return EvidenceVerdict(passed: issues.isEmpty, score: score,
                               issues: issues)
    }

    /// Klaim final per baris diperiksa dukungan tokennya di
    /// evidence. Baris klaim = >=4 token bermakna; dukungan <25%
    /// token evidence = klaim tanpa evidence. Judul/daftar
    /// pendek dilewati.
    static func unsupportedClaims(finalAnswer: String,
                                  evidence: String) -> [String] {
        // RONDE159 anti self-overlap: baris final yang
        // disalin persis ke evidence tanpa sitasi URL tidak
        // mendukung dirinya sendiri; baris ber-URL adalah
        // sitasi sumber sah dan tetap didukung.
        let finalLines159 = Set(finalAnswer
            .split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces)
                .lowercased() })
        let evidence159 = evidence.split(separator: "\n")
            .map(String.init)
            .filter { line in
                let norm = line.trimmingCharacters(
                    in: .whitespaces).lowercased()
                if finalLines159.contains(norm),
                   !norm.contains("http://"),
                   !norm.contains("https://") {
                    return false
                }
                return true
            }
            .joined(separator: "\n")
        let evTokens = CognitiveCore.tokens(evidence159)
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

    /// Acceptance node adalah syarat keberhasilan. ronde151:
    /// angka klaim ternormalisasi (termasuk kecil berunit) dan
    /// overlap token acceptance spesifik vs summary+evidence
    /// (nol overlap = node menjawab hal lain).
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
        let unsupported = claimNumbers151(in: summary)
            .subtracting(numbers(in: evidence))
        if !unsupported.isEmpty {
            issues.append("acceptance gagal: angka summary tanpa evidence "
                + unsupported.sorted().prefix(4).joined(separator: ", "))
        }
        let generic151: Set<String> = ["evidence", "nyata", "tujuan",
            "sumber", "kriteria", "berbukti", "hasil", "untuk",
            "dengan", "yang", "dari", "pada", "atau", "dan",
            "terkumpul", "disebut", "karangan", "browser",
            "dinavigasi", "halaman", "dibaca", "terpenuhi",
            "pengguna", "klaim", "final", "didukung", "tool"]
        let specific = CognitiveCore.tokens(acceptance)
            .subtracting(generic151)
        if specific.count >= 3 {
            // RONDE159: overlap acceptance dinilai dari
            // evidence saja; summary yang menggemakan
            // acceptance tidak mendukung dirinya sendiri.
            let hay = CognitiveCore.tokens(evidence)
            if specific.intersection(hay).isEmpty {
                issues.append("acceptance gagal: nol overlap token acceptance")
            }
        }
        let score = issues.isEmpty ? 1.0
            : max(0, 1 - Double(issues.count) * 0.34)
        return EvidenceVerdict(passed: issues.isEmpty, score: score,
                               issues: issues)
    }
}

// MARK: - Wave paralel ronde150

enum WavePlanner151 {
    /// Batch resource-based ronde151: node resource "parallel"
    /// konkuren maks 3; node resource eksklusif (browser/pc/
    /// sandbox/unknown/dll) selalu sendirian. Resource dari
    /// tool ditawarkan via ToolCapabilityRegistry151.
    static func batches<T>(_ wave: [T], resource: (T) -> String,
                           maxParallel: Int = 3) -> [[T]] {
        var out: [[T]] = []; var current: [T] = []
        func flush() {
            if !current.isEmpty { out.append(current); current = [] }
        }
        for node in wave {
            if resource(node) == "parallel" {
                current.append(node)
                if current.count >= max(1, maxParallel) { flush() }
            } else {
                flush(); out.append([node])
            }
        }
        flush()
        return out
    }
}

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

// MARK: - Unified dispatcher ronde151

/// Satu keputusan rute di awal agentLoop; executor dipilih
/// switch atas enum ini dan label terminal = executor nyata
/// (audit ronde150: UnifiedRuntime150 hanya label log,
/// keputusan tersebar, benchmark jalan tiap agentLoop).
/// Adapter deterministik/legacy/graf tetap executor di dalam
/// dispatcher yang sama, bukan otak terpisah.
enum RuntimeRoute151: String, Equatable {
    case secretLegacyGated, deterministicBrowserRead, newsGraph
    case multiStepGraph, benchmarkApex, benchmarkCore6, appControl
    case browserGoalGrounded, browserGraph, researchGraph
    case team, legacyDirect

    var label: String { "RuntimeRoute151:\(rawValue)" }
    var taskKind: String {
        switch self {
        case .deterministicBrowserRead, .browserGoalGrounded,
             .browserGraph: return "browser"
        case .newsGraph, .multiStepGraph, .researchGraph:
            return "research"
        case .benchmarkApex, .benchmarkCore6, .appControl,
             .team, .legacyDirect, .secretLegacyGated:
            return "chat"
        }
    }
    /// Presedensi persis perilaku ronde150 yang terbukti:
    /// URL eksplisit > berita > multi-step chat > intent V3 >
    /// team > legacy. Secret tidak masuk graf/adapter.
    static func decide(isSecret: Bool, hasExplicitURL: Bool,
                       isNews: Bool, strategy: CognitiveStrategy,
                       intentKind: String, useV3: Bool,
                       teamMode: Bool,
                       hasBrowserGoal: Bool) -> RuntimeRoute151 {
        if !isSecret && hasExplicitURL { return .deterministicBrowserRead }
        if !isSecret && isNews { return .newsGraph }
        if useV3 && intentKind == "chat"
            && strategy == .multiStepGraph && !isSecret {
            return .multiStepGraph
        }
        if useV3 && intentKind != "chat" {
            switch intentKind {
            case "benchmarkApex": return .benchmarkApex
            case "benchmarkCore6": return .benchmarkCore6
            case "appControl": return .appControl
            case "browser":
                return (!isSecret && hasBrowserGoal)
                    ? .browserGoalGrounded : .browserGraph
            case "research": return .researchGraph
            default: break
            }
        }
        if teamMode { return .team }
        return isSecret ? .secretLegacyGated : .legacyDirect
    }
}

/// Kompatibilitas label lama; keputusan nyata RuntimeRoute151.
enum UnifiedRuntime150 {
    static func route(strategy: CognitiveStrategy,
                      hasExplicitURL: Bool, isNews: Bool,
                      isSecret: Bool) -> String {
        RuntimeRoute151.decide(
            isSecret: isSecret, hasExplicitURL: hasExplicitURL,
            isNews: isNews, strategy: strategy, intentKind: "chat",
            useV3: true, teamMode: false,
            hasBrowserGoal: false).label
    }
}

// MARK: - Benchmark151 (12 tugas directive, skor eksekusi nyata)

enum BenchmarkLayer151: String, Equatable {
    case unit, integration, runtimeModel, e2e, device
}

enum AgentBenchmark151 {
    struct Task151: Equatable {
        var id: String; var area: String; var prompt: String
        var acceptance: String; var layer: BenchmarkLayer151
    }
    /// 12 area directive. Skor HANYA dari hasil eksekusi nyata
    /// yang diserahkan pemanggil per lapis; tanpa hasil =
    /// belum diuji di lapis itu, bukan lulus. Unit/integration
    /// emulator tidak pernah dihitung sebagai device.
    static let tasks: [Task151] = [
        .init(id: "b151-01-kompleks", area: "instruksi kompleks",
              prompt: "Riset berita web3 hari ini lalu bandingkan dengan kemarin dan buat ringkasan bersumber",
              acceptance: "assess kompleksitas>=3, rencana multi-node",
              layer: .unit),
        .init(id: "b151-02-planning", area: "planning multi-step",
              prompt: "cek berita web3 dan harga bitcoin hari ini lalu gabungkan",
              acceptance: "2 node klausa independen + verify berdependensi",
              layer: .unit),
        .init(id: "b151-03-dekomposisi", area: "dynamic decomposition",
              prompt: "buka situs yang gagal dimuat lalu cari beritanya lewat pencarian",
              acceptance: "node gagal memicu recovery beda profil/strategi",
              layer: .integration),
        .init(id: "b151-04-paralel", area: "parallel subagent",
              prompt: "cek berita web3 dan harga bitcoin hari ini lalu gabungkan",
              acceptance: "node riset tanpa browser_* satu batch konkuren, verify menunggu",
              layer: .integration),
        .init(id: "b151-05-konteks", area: "context inheritance",
              prompt: "Riset berita web3 hari ini lalu bandingkan dengan kemarin dan buat ringkasan bersumber",
              acceptance: "subagen menerima tujuan induk+artefak dependensi+playbook",
              layer: .integration),
        .init(id: "b151-06-memory", area: "memory retrieval",
              prompt: "apa fokus web3 saya dan berita terbarunya hari ini",
              acceptance: "recall relevan terfilter overlap + berita bersumber",
              layer: .runtimeModel),
        .init(id: "b151-07-tool", area: "tool selection",
              prompt: "berapa 17 kali 24 tambah 8",
              acceptance: "validator registry menolak tool tak dikenal sebelum dispatch; 416",
              layer: .unit),
        .init(id: "b151-08-browser", area: "browser interaction",
              prompt: "Buka browser ke news.ycombinator.com, baca 5 topik teratas, dan ringkas untukku",
              acceptance: "navigasi nyata, 5 topik nyata, toolCount>=2",
              layer: .device),
        .init(id: "b151-09-recovery", area: "error recovery",
              prompt: "buka GitHub di browser buat/ambil token",
              acceptance: "browser dibuka ke halaman token, login Ambil Alih",
              layer: .device),
        .init(id: "b151-10-koreksi", area: "self-correction",
              prompt: "ada berita apa hari ini soal web3",
              acceptance: "verifier gagal memicu satu repair sintesis dari evidence SUCCEEDED",
              layer: .runtimeModel),
        .init(id: "b151-11-evidence", area: "evidence verification",
              prompt: "ada berita apa hari ini soal web3",
              acceptance: ">=1 baris/angka tanpa evidence ditolak; angka Indonesia ternormalisasi",
              layer: .unit),
        .init(id: "b151-12-routing", area: "completion/model routing",
              prompt: "perbaiki bug fungsi swift ini lalu compile",
              acceptance: "taskKind coding dari profil/strategi; outcome persisten per kandidat",
              layer: .integration),
    ]
    static func score(results: [String: Bool],
                      layer: BenchmarkLayer151? = nil)
        -> (passed: Int, total: Int, untested: [String]) {
        let scoped = layer.map { l in tasks.filter { $0.layer == l } }
            ?? tasks
        return (scoped.filter { results[$0.id] == true }.count,
                scoped.count,
                scoped.map(\.id).filter { results[$0] == nil })
    }
}

/// Deskriptor ronde150 dipertahankan untuk riwayat; skor
/// ronde151 memakai AgentBenchmark151.
enum AgentBenchmark150 {
    struct Task150: Equatable {
        var id: String; var area: String; var prompt: String
        var acceptance: String
    }
    static let tasks: [Task150] = AgentBenchmark151.tasks.prefix(8).map {
        Task150(id: $0.id, area: $0.area, prompt: $0.prompt,
                acceptance: $0.acceptance)
    }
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
            && !(complex.plan.last?.dependsOn.isEmpty ?? true),
          "rencana \(complex.plan.map(\.id).joined(separator: "→"))")
        let dyn = CognitiveCore.recoveryNode(
            failed: CognitivePlanNode(id: "main", title: "Browser",
                                      profile: "browser", task: "buka github"),
            failureSummary: "navigasi gagal")
        t("3 dynamic decomposition/replan",
          dyn.profile == "researcher" && dyn.id == "main-recovery",
          "recovery profil \(dyn.profile)")
        let parallel151 = CognitiveCore.assess(
            goal: "cek berita web3 dan harga bitcoin hari ini lalu gabungkan")
        t("4 parallel subagent",
          parallel151.plan.count == 3
            && parallel151.plan[0].toolOverride
                == ToolCapabilityRegistry151.parallelResearchTools
            && parallel151.plan.last?.dependsOn == ["clause-1", "clause-2"],
          "klausa independen paralel tanpa browser_*, verify menunggu")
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
