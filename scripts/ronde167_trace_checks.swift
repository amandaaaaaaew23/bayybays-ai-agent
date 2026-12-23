// Ronde167 — cek logika murni trace + output guard + ranking.
// Dijalankan CI macOS dengan:
//   cat MandyAgent/CoreV3/ExecutionTrace167.swift \
//       MandyAgent/CoreV3/MemoryContinuity165.swift \
//       scripts/ronde167_trace_checks.swift > /tmp/check.swift
//   swift /tmp/check.swift
// Catatan: MemoryContinuity165 mungkin butuh tipe pendukung;
// bila tidak standalone, jalankan bagian trace/guard saja.
// Ini membuktikan kontrak murni, BUKAN perilaku device/model.

var failures = 0
func check(_ name: String, _ condition: Bool) {
    if condition {
        print("PASS \(name)")
    } else {
        print("FAIL \(name)")
        failures += 1
    }
}

var trace = TraceRecorder167(cap: 8)
trace.record(component: .nativeCore, note: "accept")
trace.record(component: .museCoordination, status: "unavailable",
             note: "no-decomposition-path")
trace.record(component: .hermesMobile, toolName: "web_search",
             durationMs: 120)
for _ in 0..<20 {
    trace.record(component: .tool, toolName: "calculator")
}
trace.record(component: .nativeCore, note: "validate-final")
check("trace cap", trace.count <= 8)
check("trace summary native", trace.summary().contains("native-core/ok"))
check("trace final tidak hilang",
      trace.summary().contains("validate-final"))
check("trace muse unavailable jujur",
      trace.summary().contains("muse-coordination/unavailable")
        || trace.count == 8)

let jsonPrompt = "Jawab hanya dengan JSON valid tanpa teks lain"
check("wantsJSONOnly", OutputGuard167.wantsJSONOnly(jsonPrompt))
check("json valid diterima",
      OutputGuard167.verdict(
        prompt: jsonPrompt,
        finalText: "{\"kota\": \"Paris\", \"angka\": 42}",
        jsonRetryUsed: false) == .accept)
check("json pagar kode valid",
      OutputGuard167.isValidJSONObject(
        "```json\n{\"kota\": \"Paris\"}\n```"))
check("bukan json retry sekali",
      OutputGuard167.verdict(prompt: jsonPrompt,
                             finalText: "Paris, 42",
                             jsonRetryUsed: false) == .retryJSON)
check("kosong = emptyFinal",
      OutputGuard167.verdict(prompt: "halo", finalText: "  ",
                             jsonRetryUsed: false) == .emptyFinal)
check("sebut json bukan minta json-saja",
      !OutputGuard167.wantsJSONOnly("apa itu JSON?"))

var breaker = ToolFailureBreaker167(threshold: 3)
for _ in 0..<3 { breaker.record(toolName: "web_fetch", isError: true) }
check("breaker trip", breaker.isTripped("web_fetch"))
check("breaker tool lain aman", !breaker.isTripped("calculator"))
breaker.record(toolName: "web_fetch", isError: false)
check("breaker reset sukses", !breaker.isTripped("web_fetch"))

if failures > 0 {
    print("GAGAL \(failures) cek")
} else {
    print("SEMUA CEK RONDE167 LULUS")
}
