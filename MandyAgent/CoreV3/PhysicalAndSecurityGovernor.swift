import Foundation
import Darwin
import UIKit
import Combine
// Governor fisik + keamanan: satu-satunya "batas" yang sah adalah fisika iOS
// (memori/termal/lifecycle) dan isolasi secret — bukan caps buatan.
//
// Dua sentinel (dual sentinel):
// 1. Surrogate: secret asli tidak pernah masuk prompt/log/SQLite. Yang
//    beredar hanya placeholder {{SECRET:nama}}; nilai Keychain disuntik di
//    lapisan transport sesaat sebelum kirim, lalu jawaban disensor balik.
//    Teks yang mengandung secret mentah = blokir keras di egress.
// 2. Taint: setelah membaca konten tak tepercaya (web, hasil browser,
//    artefak sub-agen browser), sesi menjadi tainted. Aksi tulis/keluar
//    naik tier dan butuh persetujuan 1-tap sampai user membersihkannya.
//
// Governor fisik membaca memori tersedia (os_proc_available_memory),
// keadaan termal, low-power mode, dan baterai untuk menentukan zona,
// paralelisme, jumlah WebView, dan apakah spawn sub-agen aman.
enum MemoryZone: String, Sendable { case green, yellow, red }
enum ThermalZone: String, Sendable { case nominal, fair, serious, critical }
enum ApprovalTier: Int, Sendable, Comparable {
    case read = 0
    case reversibleWrite = 1
    case destructive = 2
    static func < (lhs: ApprovalTier, rhs: ApprovalTier) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
    var label: String {
        switch self {
        case .read: return "baca"
        case .reversibleWrite: return "tulis-terbalikkan"
        case .destructive: return "destruktif/keluar"
        }
    }
    /// Tier 2 selalu butuh persetujuan eksplisit user (1-tap).
    var requiresUserTap: Bool { self == .destructive }
}
/// Keputusan sentinel untuk satu aksi keluar.
enum SentinelDecision: String, Sendable {
    case allow          // jalan tanpa tanya
    case needsApproval  // tampilkan persetujuan 1-tap
    case block          // jangan pernah jalan (secret mentah/surrogate asing)
}
struct SentinelVerdict: Sendable {
    var decision: SentinelDecision; var tier: ApprovalTier; var reasons: [String]
    var summary: String {
        "\(decision.rawValue) tier=\(tier.label)"
            + (reasons.isEmpty ? "" : " — " + reasons.joined(separator: "; "))
    }
}
/// Satu potret keadaan fisik untuk riwayat/telemetri lokal.
struct GovernorSnapshot: Codable, Sendable {
    var at: Double; var availableMemoryMB: Int; var zone: String
    var thermal: String; var lowPower: Bool; var tainted: Bool
}
private struct GovernorSecretPattern: Sendable { let pattern: String; let template: String }

@MainActor
final class PhysicalAndSecurityGovernor: ObservableObject {
    static let shared = PhysicalAndSecurityGovernor()
    /// true setelah membaca konten tak tepercaya: write/POST keluar
    /// butuh persetujuan 1-tap (pola sentinel/taint).
    @Published private(set) var isTainted = false
    private(set) var taintSource: String = ""
    private(set) var taintedAt: Date?
    private(set) var taintEpisodes = 0
    private(set) var lastPressureWarningAt: Date?
    private(set) var snapshots: [GovernorSnapshot] = []
    /// Nama surrogate yang sah terdaftar ({{SECRET:nama}}). Surrogate di
    /// luar daftar ini dianggap asing dan diblokir di egress.
    private(set) var registeredSurrogates: Set<String> = []
    private var observers: [NSObjectProtocol] = []
    private var pressureSource: DispatchSourceMemoryPressure?
    private init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        installObservers()
        recordSnapshot()
    }

    // MARK: - Fisik: memori / termal / daya
    var availableMemoryMB: Int { Int(os_proc_available_memory()) / 1_048_576 }
    nonisolated static func zone(forAvailableMB mb: Int) -> MemoryZone {
        switch mb {
        case 650...: return .green
        case 300..<650: return .yellow
        default: return .red
        }
    }
    var zone: MemoryZone { Self.zone(forAvailableMB: availableMemoryMB) }
    var thermalZone: ThermalZone {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .fair
        }
    }
    var thermalOK: Bool { thermalZone == .nominal || thermalZone == .fair }
    var isLowPowerMode: Bool { ProcessInfo.processInfo.isLowPowerModeEnabled }
    /// Persentase baterai 0-100, nil bila tidak diketahui (simulator).
    var batteryPercent: Int? {
        let level = UIDevice.current.batteryLevel
        guard level >= 0 else { return nil }
        return Int(level * 100)
    }
    var isCharging: Bool {
        UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
    }
    /// Skor tekanan gabungan 0 (santai) - 100 (kritis) untuk UI/telemetri.
    var pressureScore: Int {
        var score = 0
        switch zone { case .green: score += 0; case .yellow: score += 35; case .red: score += 65 }
        switch thermalZone {
        case .nominal: score += 0
        case .fair: score += 10
        case .serious: score += 25
        case .critical: score += 35
        }
        if isLowPowerMode { score += 10 }
        if let battery = batteryPercent, battery < 15, !isCharging { score += 10 }
        return min(100, score)
    }
    /// Paralelisme mengikuti fisika, bukan angka kaku.
    var maxParallelWorkers: Int {
        switch thermalZone {
        case .serious, .critical: return 1
        case .nominal, .fair: break
        }
        switch zone {
        case .red: return 1
        case .yellow: return isLowPowerMode ? 1 : 2
        case .green:
            if isLowPowerMode { return 2 }
            return thermalZone == .fair ? 3 : 4
        }
    }
    var maxWebViews: Int {
        guard thermalOK, zone == .green, !isLowPowerMode else { return 1 }
        return 2
    }
    var canSpawn: Bool { zone != .red && thermalOK }
    /// Alasan spawn ditunda (nil bila boleh) — untuk pesan ke user/model.
    var spawnDenialReason: String? {
        if zone == .red {
            return "memori tersedia \(availableMemoryMB)MB (zona merah)"
        }
        if !thermalOK {
            return "termal \(thermalZone.rawValue), tunggu perangkat dingin"
        }
        return nil
    }
    /// Anggaran konteks/artefak menyusut mengikuti zona agar tidak OOM.
    var maxContextChars: Int {
        switch zone { case .green: return 24_000; case .yellow: return 12_000; case .red: return 4_000 }
    }
    var maxArtifactChars: Int {
        switch zone { case .green: return 2_000; case .yellow: return 1_200; case .red: return 600 }
    }
    /// Saat tekanan tinggi, checkpoint graf/DB sebelum lanjut.
    var shouldCheckpoint: Bool {
        zone == .red || thermalZone == .serious || thermalZone == .critical
    }

    // MARK: - Sentinel 2: taint
    func markTainted(source: String = "web") {
        if !isTainted {
            taintEpisodes += 1
            taintedAt = Date()
        }
        isTainted = true
        taintSource = source
    }
    /// Hanya user (atau awal sesi bersih) yang boleh membersihkan taint;
    /// model/konten web tidak pernah bisa memanggil ini secara sah.
    func clearTaint() {
        isTainted = false
        taintSource = ""
        taintedAt = nil
    }
    var taintAgeSeconds: Int {
        guard let taintedAt else { return 0 }
        return Int(Date().timeIntervalSince(taintedAt))
    }

    // MARK: - Sentinel 1: surrogate registry
    nonisolated static func isValidSurrogateName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-"
        }
    }
    func registerSurrogate(_ name: String) {
        guard Self.isValidSurrogateName(name) else { return }
        registeredSurrogates.insert(name)
    }
    func unregisterSurrogate(_ name: String) {
        registeredSurrogates.remove(name)
    }
    /// Nama-nama {{SECRET:nama}} di teks (REDACTED bukan surrogate).
    nonisolated static func surrogateNames(in text: String) -> [String] {
        let pattern = #"\{\{SECRET:([A-Za-z0-9_-]+)\}\}"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard match.numberOfRanges > 1, let r = Range(match.range(at: 1), in: text) else { return nil }
            let name = String(text[r])
            return name == "REDACTED" ? nil : name
        }
    }
    nonisolated static func containsSurrogate(_ text: String) -> Bool {
        !surrogateNames(in: text).isEmpty
    }

    // MARK: - Tier persetujuan
    // Ronde 19 (Carbon): clipboard_read destruktif (konfirmasi wajib
    // tainted maupun bersih) karena isinya masuk konteks LLM eksternal.
    static let ronde31Marker = "ronde31-governor-failclosed-unknown-tool"
    nonisolated private static let destructiveTools: [String] = [ "pc_exec", "shell_exec", "js_eval", "http_request", "file_delete", "connector_call", "mcp_call",
        "wallet", "send_message", "vm_action", "vm_sandbox_exec", "payment", "transfer_funds", "uninstall", "browser_submit", "form_submit", "post_message", "send_email", "delete_account", "factory_reset", "clipboard_read", "job_delete", "toggle_tool", "set_model", "set_persona", "set_system_prompt", "set_privacy", "set_agent_limits", ]
    /// ronde31: hanya tool baca yang dikenal persis yang boleh tier read;
    /// tool tak dikenal fail-closed ke destructive, bukan read.
    nonisolated private static let readTools: Set<String> = [ "get_datetime", "web_search", "web_fetch", "file_list", "file_read",
        "browser_read_dom", "browser_snapshot", "browser_wait", "browser_find", "browser_screenshot", "browser_tabs",
        "calculator", "calendar_events", "device_info", "app_knowledge", "agent_plan", "benchmark_apex12",
        "benchmark_core6", "job_list", "pc_list", "pc_status", "vm_list", "contacts_search", "location_current",
        "csv_quick_stats", "text_hash_stats", "jwt_inspect", "memory_read", "specialist_profile", ]
    nonisolated private static let writeTools: [String] = [ "file_write", "file_append", "browser_click", "browser_type",
        "browser_chat_turn", "app_control", "job_create", "memory", "skill_install", "clipboard_write", "reminder_create",
        "plugin_install", "settings_write", "outbox", "browser_navigate", "calendar_create", "note_write", ]
    /// Pola argumen yang menaikkan tool apa pun ke tier destruktif.
    nonisolated private static let destructiveArgPatterns: [String] = [ "rm -rf", "rm -fr", "drop table", "drop database", "truncate table",
        "mkfs", "dd if=", ":(){", "chmod 777", "sudo ", "curl | sh", "curl|sh", "wget | sh", "format c:", "del /s", "shutdown", "reboot", ]
    /// Tier persetujuan per tool. Tainted menaikkan write keluar ke tier 2.
    func tier(forTool name: String) -> ApprovalTier {
        Self.tier(forTool: name, tainted: isTainted)
    }
    nonisolated static func tier(forTool name: String, tainted: Bool) -> ApprovalTier {
        let key = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty { return .destructive }
        if destructiveTools.contains(where: { key.contains($0) }) {
            return .destructive
        }
        if readTools.contains(key) { return .read }
        if writeTools.contains(where: { key.contains($0) }) {
            return tainted ? .destructive : .reversibleWrite
        }
        return .destructive // ronde31-governor-failclosed-unknown-tool
    }
    nonisolated static func tier(forTool name: String, argumentsJSON: String, tainted: Bool) -> ApprovalTier {
        var result = tier(forTool: name, tainted: tainted)
        let args = argumentsJSON.lowercased()
        if destructiveArgPatterns.contains(where: { args.contains($0) }) { result = .destructive }
        if tainted, result == .reversibleWrite, args.contains("http://") || args.contains("https://") { result = .destructive }
        return result
    }
    /// Tier dengan inspeksi argumen: pola destruktif di JSON argumen atau
    /// URL keluar saat tainted menaikkan tier ke destruktif.
    func tier(forTool name: String, argumentsJSON: String) -> ApprovalTier {
        Self.tier(forTool: name, argumentsJSON: argumentsJSON, tainted: isTainted)
    }
    func needsApproval(tool name: String) -> Bool {
        tier(forTool: name) == .destructive
    }
    func needsApproval(tool name: String, argumentsJSON: String) -> Bool {
        tier(forTool: name, argumentsJSON: argumentsJSON) == .destructive
    }

    // MARK: - Putusan sentinel gabungan
    /// Periksa satu aksi keluar: secret mentah/surrogate asing = block,
    /// tier destruktif = needsApproval, selain itu allow.
    func inspect(tool: String, text: String) -> SentinelVerdict {
        Self.inspect(tool: tool, text: text, tainted: isTainted, allowedSurrogates: registeredSurrogates)
    }
    /// ronde31: overload terikat argumen; persetujuan menilai JSON persis ini.
    func inspect(tool: String, text: String, argumentsJSON: String) -> SentinelVerdict {
        Self.inspect(tool: tool, text: text, argumentsJSON: argumentsJSON, tainted: isTainted, allowedSurrogates: registeredSurrogates)
    }
    nonisolated static func inspect(tool: String, text: String, argumentsJSON: String, tainted: Bool, allowedSurrogates: Set<String>) -> SentinelVerdict {
        inspect(tool: tool, text: text + "\n" + argumentsJSON, tainted: tainted, allowedSurrogates: allowedSurrogates,
                tierOverride: tier(forTool: tool, argumentsJSON: argumentsJSON, tainted: tainted), argumentsChecked: true)
    }
    nonisolated static func inspect(tool: String, text: String, tainted: Bool, allowedSurrogates: Set<String>) -> SentinelVerdict {
        inspect(tool: tool, text: text, tainted: tainted, allowedSurrogates: allowedSurrogates,
                tierOverride: nil, argumentsChecked: false)
    }
    private nonisolated static func inspect(tool: String, text: String, tainted: Bool, allowedSurrogates: Set<String>,
                                            tierOverride: ApprovalTier?, argumentsChecked: Bool) -> SentinelVerdict {
        let tier = tierOverride ?? tier(forTool: tool, tainted: tainted)
        var reasons: [String] = []
        if containsRawSecret(text) {
            reasons.append("secret mentah terdeteksi, hanya placeholder sentinel ber-spasi {{ SECRET : nama }} yang boleh disebut")
            return SentinelVerdict(decision: .block, tier: .destructive, reasons: reasons)
        }
        let foreign = surrogateNames(in: text).filter { !allowedSurrogates.contains($0) }
        if !foreign.isEmpty {
            reasons.append("surrogate tidak terdaftar: \(foreign.joined(separator: ","))")
            return SentinelVerdict(decision: .block, tier: .destructive, reasons: reasons)
        }
        if tier == .destructive {
            reasons.append(tainted ? "sesi tainted, aksi keluar butuh persetujuan user" : "tool destruktif/keluar butuh persetujuan user")
            return SentinelVerdict(decision: .needsApproval, tier: tier, reasons: reasons)
        }
        // ronde31: API lama tanpa argumen tidak boleh mengizinkan tulis;
        // argumen belum diperiksa = fail-closed minta persetujuan.
        if tier != .read && !argumentsChecked {
            reasons.append("argumen belum diperiksa (ronde31-governor-failclosed-unknown-tool)")
            return SentinelVerdict(decision: .needsApproval, tier: tier, reasons: reasons)
        }
        return SentinelVerdict(decision: .allow, tier: tier, reasons: reasons)
    }

    // MARK: - Redaksi secret mentah
    /// (pola regex, template pengganti). Urutan penting: blok private key
    /// dan token berprefix spesifik sebelum pola penugasan generik.
    /// Placeholder {{SECRET:...}} sengaja tidak cocok pola mana pun.
    nonisolated private static let secretPatterns: [GovernorSecretPattern] = [
        GovernorSecretPattern(pattern: #"(?s)-----BEGIN [A-Z ]*PRIVATE KEY-----.*?-----END [A-Z ]*PRIVATE KEY-----"#, template: "{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"sk-(?:ant-|proj-)?[A-Za-z0-9_-]{16,}"#, template: "{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"[sr]k_live_[A-Za-z0-9]{16,}"#, template: "{{ SECRET : REDACTED }}"), GovernorSecretPattern(pattern: #"gh[pousr]_[A-Za-z0-9]{20,}"#, template: "{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"github_pat_[A-Za-z0-9_]{20,}"#, template: "{{ SECRET : REDACTED }}"), GovernorSecretPattern(pattern: #"AKIA[0-9A-Z]{16}"#, template: "{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"AIza[0-9A-Za-z_-]{20,}"#, template: "{{ SECRET : REDACTED }}"), GovernorSecretPattern(pattern: #"xox[baprs]-[A-Za-z0-9-]{10,}"#, template: "{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#, template: "{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"(?i)(bearer\s+)[A-Za-z0-9._-]{16,}"#, template: "$1{{ SECRET : REDACTED }}"),
        GovernorSecretPattern(pattern: #"(?i)(api[_-]?key|access[_-]?token|auth[_-]?token|password|passwd|private[_ ]?key|seed phrase|mnemonic|secret)\s*[:=]\s*(?!\{\{)[^\s,;]{8,}"#, template: "$1={{ SECRET : REDACTED }}"),
    ]
    /// Prefix legacy: deteksi lama dipertahankan walau token pendek.
    nonisolated private static let legacyPrefixes = [ "sk-", "ghp_", "AKIA", "xoxb-", "-----BEGIN", ]
    /// Secret hanya boleh lewat placeholder; nilai Keychain tidak pernah
    /// masuk prompt/SQLite/log. Deteksi pola secret mentah untuk redaksi.
    nonisolated static func containsRawSecret(_ text: String) -> Bool {
        if legacyPrefixes.contains(where: { text.contains($0) }) { return true }
        let range = NSRange(text.startIndex..., in: text)
        for entry in secretPatterns {
            let pattern = entry.pattern
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            if regex.firstMatch(in: text, range: range) != nil { return true }
        }
        return false
    }
    nonisolated static func redact(_ text: String) -> String {
        var out = text
        for entry in secretPatterns {
            let pattern = entry.pattern
            let template = entry.template
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let range = NSRange(out.startIndex..., in: out)
            out = regex.stringByReplacingMatches( in: out, range: range, withTemplate: template)
        }
        // Sisa prefix legacy (token pendek yang lolos regex): potong tokennya.
        for prefix in ["sk-", "ghp_", "AKIA", "xoxb-"] {
            while let r = out.range(of: prefix) {
                let tail = out[r.lowerBound...].prefix(while: { !$0.isWhitespace })
                let end = out.index(r.lowerBound, offsetBy: tail.count)
                out.replaceSubrange(r.lowerBound..<end, with: "{{ SECRET : REDACTED }}")
            }
        }
        // Blok BEGIN tanpa END: buang dari penanda sampai akhir teks.
        if let r = out.range(of: "-----BEGIN") {
            out.replaceSubrange(r.lowerBound..., with: "{{ SECRET : REDACTED }}")
        }
        return out
    }
    /// Redaksi untuk log/UI: secret mentah + nama surrogate disamarkan.
    nonisolated static func redactForLog(_ text: String) -> String {
        var out = redact(text)
        for name in surrogateNames(in: out) {
            out = out.replacingOccurrences( of: "{{SECRET:\(name)}}", with: "{{ SECRET : *** }}")
        }
        return out
    }

    // MARK: - Observasi tekanan & riwayat
    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver( forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.recordSnapshot() } })
        observers.append(center.addObserver( forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in
                self?.lastPressureWarningAt = Date()
                self?.recordSnapshot()
            }
        })
        observers.append(center.addObserver( forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.recordSnapshot() } })
        let source = DispatchSource.makeMemoryPressureSource( eventMask: .all, queue: .main)
        source.setEventHandler { [weak self] in
            Task { @MainActor in
                self?.lastPressureWarningAt = Date()
                self?.recordSnapshot()
            }
        }
        source.resume()
        pressureSource = source
    }
    func recordSnapshot() {
        snapshots.append(GovernorSnapshot( at: Date().timeIntervalSince1970, availableMemoryMB: availableMemoryMB, zone: zone.rawValue, thermal: thermalZone.rawValue,
            lowPower: isLowPowerMode, tainted: isTainted))
        if snapshots.count > 120 {
            snapshots.removeFirst(snapshots.count - 120)
        }
        objectWillChange.send()
    }
    var statusLine: String {
        "memori \(availableMemoryMB)MB zona \(zone.rawValue) "
            + "termal \(thermalZone.rawValue) paralel \(maxParallelWorkers) "
            + "tainted \(isTainted)"
    }
    var detailedStatusLine: String {
        var parts = [statusLine, "tekanan \(pressureScore)/100", "webview \(maxWebViews)"]
        if isLowPowerMode { parts.append("low-power") }
        if let battery = batteryPercent { parts.append("baterai \(battery)%") }
        if isTainted { parts.append("taint dari \(taintSource) \(taintAgeSeconds)s") }
        if let reason = spawnDenialReason { parts.append("spawn ditunda: \(reason)") }
        return parts.joined(separator: " · ")
    }
}
