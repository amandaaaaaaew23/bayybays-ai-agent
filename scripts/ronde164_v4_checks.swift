// Ronde164 — cek logika murni AgentLoopV4.
// Dijalankan CI macOS dengan:
//   cat MandyAgent/CoreV3/AgentLoopV4.swift \
//       scripts/ronde164_v4_checks.swift > /tmp/check.swift
//   swift /tmp/check.swift
// Ini membuktikan logika kontrak V4, BUKAN perilaku device/model.
// Gerbang kecerdasan tetap suite penerimaan di acceptance/.

var failures = 0
func check(_ name: String, _ condition: Bool) {
    if condition {
        print("PASS \(name)")
    } else {
        print("FAIL \(name)")
        failures += 1
    }
}

let registry = [
    "get_datetime", "app_knowledge", "app_control", "agent_plan",
    "subagent_run", "task_graph", "task_graph_v3", "benchmark_apex12",
    "benchmark_core6", "calculator", "web_fetch", "http_request",
    "memory", "file_list", "file_read", "file_write", "clipboard_read",
    "clipboard_write", "open_url", "notify", "device_info",
    "web_search", "browser_navigate", "browser_click", "browser_type",
    "location_current", "contacts_search", "calendar_events",
    "shell_exec", "js_eval", "integration_task",
]

// Kasus historis: pertanyaan berita tidak boleh kehilangan web_search.
let news = AgentLoopV4.selectToolNames(
    available: registry, focusText: "berita terbaru hari ini")
check("berita: web_search ditawarkan", news.contains("web_search"))
check("berita: memory ditawarkan", news.contains("memory"))
check("berita: calculator ditawarkan", news.contains("calculator"))
check("berita: benchmark tidak diprivilegikan",
      !news.contains("benchmark_apex12") && !news.contains("benchmark_core6"))
check("berita: task_graph tidak diprivilegikan",
      !news.contains("task_graph") && !news.contains("task_graph_v3"))
check("toolset dibatasi cap 18", news.count <= 18)

// Tool yang disebut eksplisit selalu masuk, termasuk benchmark.
let explicit = AgentLoopV4.selectToolNames(
    available: registry, focusText: "jalankan benchmark_apex12 sekarang")
check("eksplisit: benchmark_apex12 masuk",
      explicit.contains("benchmark_apex12"))

// Inti tidak pernah terbuang walau cap kecil.
let tiny = AgentLoopV4.selectToolNames(
    available: registry, focusText: "halo", cap: 5)
check("cap kecil: inti tetap utuh",
      AgentLoopV4.coreToolNames.allSatisfy { tiny.contains($0) })

// Prompt diet: directive jauh di bawah hard-rules lama (~6.812 char).
check("directive aksi ringkas",
      AgentLoopV4.directive(isActionTask: true).count < 1_600)
check("directive casual ringkas",
      AgentLoopV4.directive(isActionTask: false).count < 600)
check("indeks pengetahuan ringkas",
      AgentLoopV4.knowledgeIndexLine.count < 400)

// Pin model per run.
check("pin: kandidat pertama dipin",
      AgentLoopV4.pinnedCandidateID(currentPin: "",
                                   rankedCandidateIDs: ["a", "b"]) == "a")
check("pin: pin lama tidak diganti ranking baru",
      AgentLoopV4.pinnedCandidateID(currentPin: "a",
                                   rankedCandidateIDs: ["b", "a"]) == "a")
check("ttft memberi ruang reasoning",
      AgentLoopV4.ttftTimeoutSeconds >= 45)

// Session log: encode/decode + derive hanya pesan model-visible.
let events = [
    AgentLoopV4.SessionEvent(type: "run/model-pinned",
                             content: "kilo:nemotron", timestamp: 1),
    AgentLoopV4.SessionEvent(type: "user/message",
                             content: "berita hari ini", timestamp: 2),
    AgentLoopV4.SessionEvent(type: "tool/result",
                             content: "hasil pencarian",
                             toolName: "web_search", timestamp: 3),
    AgentLoopV4.SessionEvent(type: "assistant/message",
                             content: "ringkasan", timestamp: 4),
]
let lines = events.compactMap(AgentLoopV4.encodeEventLine)
check("session log: semua event ter-encode JSONL", lines.count == 4)
let decoded = lines.compactMap(AgentLoopV4.decodeEventLine)
check("session log: roundtrip utuh", decoded == events)
let derived = AgentLoopV4.deriveMessages(from: decoded)
check("derive: hanya 3 pesan model-visible", derived.count == 3)
check("derive: urutan user/tool/assistant",
      derived.map { $0.role } == ["user", "tool", "assistant"])

// Claim gate: URL karangan terdeteksi, URL dari evidence lolos,
// jawaban tidak pernah diganti verifier.
let answer = "Sumber: https://contoh.id/berita dan https://karangan.id/x."
let evidence = "hasil tool memuat https://contoh.id/berita"
check("claim gate: URL karangan terdeteksi",
      AgentLoopV4.unsupportedURLs(in: answer, evidence: evidence)
        == ["https://karangan.id/x"])
check("claim gate: tanpa URL = bersih",
      AgentLoopV4.unsupportedURLs(in: "jawaban biasa", evidence: "")
        .isEmpty)

if failures > 0 {
    print("RONDE164 V4 CHECKS: \(failures) GAGAL")
    fatalError("ronde164 v4 checks failed")
}
print("RONDE164 V4 CHECKS: SEMUA LULUS")
